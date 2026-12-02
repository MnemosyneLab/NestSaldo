//go:build perf

package application

import (
	"context"
	"runtime"
	"sort"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func BenchmarkUpcomingActionsScale(b *testing.B) {
	spy := &upcomingSnapshotSpy{snapshot: upcomingScaleSnapshot()}
	s := NewService(spy)
	s.SetClock(func() time.Time { return time.Date(2026, 10, 11, 4, 0, 0, 0, time.UTC) })
	ctx := context.Background()
	snapshot := spy.snapshot
	sources, e := s.liquiditySources(snapshot)
	if e != nil {
		b.Fatal(e)
	}
	b.Run("projection", func(b *testing.B) {
		for i := 0; i < b.N; i++ {
			if _, e := domain.ProjectUpcomingActions(s.clock(), snapshot.Portfolio.Origin.Timezone, snapshot.Portfolio.Household.BaseCurrency, sources, snapshot.Portfolio.Accounts); e != nil {
				b.Fatal(e)
			}
		}
	})
	b.Run("endpoint", func(b *testing.B) {
		for i := 0; i < b.N; i++ {
			if _, e := s.UpcomingActions(ctx); e != nil {
				b.Fatal(e)
			}
		}
	})

}

// Timing ratios are a report, not a noisy CI correctness assertion.
func TestUpcomingActionsPerformanceReport(t *testing.T) {
	spy := &upcomingSnapshotSpy{snapshot: upcomingScaleSnapshot()}
	s := NewService(spy)
	s.SetClock(func() time.Time { return time.Date(2026, 10, 11, 4, 0, 0, 0, time.UTC) })
	ctx := context.Background()
	snapshot := spy.snapshot
	sources, e := s.liquiditySources(snapshot)
	if e != nil {
		t.Fatal(e)
	}
	measure := func(fn func() error) time.Duration {
		for i := 0; i < 3; i++ {
			if e := fn(); e != nil {
				t.Fatal(e)
			}
		}
		samples := []time.Duration{}
		for i := 0; i < 20; i++ {
			start := time.Now()
			if e := fn(); e != nil {
				t.Fatal(e)
			}
			samples = append(samples, time.Since(start))
		}
		sort.Slice(samples, func(i, j int) bool { return samples[i] < samples[j] })
		return samples[18]
	}
	projection := measure(func() error {
		_, e := domain.ProjectUpcomingActions(s.clock(), snapshot.Portfolio.Origin.Timezone, snapshot.Portfolio.Household.BaseCurrency, sources, snapshot.Portfolio.Accounts)
		return e
	})
	endpoint := measure(func() error { _, e := s.UpcomingActions(ctx); return e })
	t.Logf("%s/%s %s; 500 cash accounts / 500 products; warmed 20-run P95 projection=%s endpoint=%s", runtime.GOOS, runtime.GOARCH, runtime.Version(), projection, endpoint)

}
