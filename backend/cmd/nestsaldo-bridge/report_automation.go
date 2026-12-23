package main

import (
	"context"
	"log/slog"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

// Session operations are serialized by withOpenSession. The worker never
// borrows a bridge handle, reopens a path or waits for the session mutex.
func (m *managementSession) startReports(prefs settings.Settings) {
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
				slog.Warn("automatic wealth report check deferred")
				timer.Reset(30 * time.Second)
			case more:
				timer.Reset(250 * time.Millisecond)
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
