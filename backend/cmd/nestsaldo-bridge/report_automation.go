package main

import (
	"context"
	"errors"
	"log/slog"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func sanitizedReportErrorCode(err error) string {
	var problem *domain.Error
	if errors.As(err, &problem) && problem.Code != "" {
		return string(problem.Code)
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "deadline_exceeded"
	}
	if errors.Is(err, context.Canceled) {
		return "canceled"
	}
	return "internal"
}

// Session operations are serialized by withOpenSession. The worker never
// borrows a bridge handle, reopens a path or waits for the session mutex.
func (m *managementSession) startReports(prefs settings.Settings) {
	m.stopReports()
	if !prefs.AutoGenerateReports && !prefs.AutoUpdateReports {
		return
	}
	sweep := m.app.NewWealthReportSweep(prefs)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	m.cancelReports = func() {
		cancel()
		<-done
	}
	go func() {
		defer close(done)
		timer := time.NewTimer(time.Second)
		defer timer.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-timer.C:
			}
			published, more, err := sweep.Step(ctx)
			if ctx.Err() != nil {
				return
			}
			if published {
				m.reportRevision.Add(1)
			}
			// One timer coalesces writes and clock changes, including sleep.
			// Yield between periods and back off on a busy gate or failure.
			switch {
			case err != nil:
				slog.Warn("automatic wealth report check deferred",
					"period", sweep.LastPeriod(),
					"error_code", sanitizedReportErrorCode(err))
				timer.Reset(30 * time.Second)
			case more:
				timer.Reset(250 * time.Millisecond)
			case sweep.DeferredRetry():
				timer.Reset(30 * time.Second)
			default:
				timer.Reset(5 * time.Second)
			}
		}
	}()
}

// Called after a policy edit, including a failed save. Resume only from
// persisted settings and leave unrelated preference edits out of this path.
func (m *managementSession) reloadReports() {
	prefs, err := m.store.Load()
	if err != nil {
		slog.Warn("automatic wealth report preferences unavailable")
		return
	}
	m.startReports(prefs)
}

func (m *managementSession) stopReports() {
	if m.cancelReports != nil {
		m.cancelReports()
		m.cancelReports = nil
	}
}
