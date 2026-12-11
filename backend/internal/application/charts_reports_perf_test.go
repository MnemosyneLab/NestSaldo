//go:build perf

package application

import (
	"fmt"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture/repos"
)

func medianDuration(values []time.Duration) time.Duration {
	if len(values) == 0 {
		return 0
	}
	copied := append([]time.Duration(nil), values...)
	slices.Sort(copied)
	return copied[len(copied)/2]
}

// TestChartsAndReportsPerformanceBaseline measures realistic synthetic ledger
// performance across Overview, NetWorthTrend, SnapshotCoverage, ReturnAnalysis,
// AssetChange, and AssetStructure with SQL query and row breakdowns.
func TestChartsAndReportsPerformanceBaseline(t *testing.T) {
	cfg := reviewPerfConfig{
		Accounts:        12,
		Instruments:     25,
		Holdings:        50,
		Rules:           1,
		HistoryDays:     180,
		Quotes:          4500,
		CashActivities:  200,
		MixedActivities: 30,
	}
	fixture := newReviewPerfFixture(t, cfg)
	ctx := t.Context()

	// Prebuild all closed daily snapshots once so reads reflect steady-state usage.
	originDate := fixture.start.Format(time.DateOnly)
	lastClosed := fixture.now.AddDate(0, 0, -1).Format(time.DateOnly)
	if err := fixture.service.ensureClosedDaySnapshots(ctx, originDate, lastClosed); err != nil {
		t.Fatalf("prebuild closed snapshots: %v", err)
	}

	metrics := enableReviewSQLMetrics(t, fixture)
	// Recreate service with fresh memo over the metrics-instrumented DB.
	newSvc := func() *Service {
		svc := NewService(repos.New(fixture.db))
		svc.setClock(func() time.Time { return *fixture.now })
		return svc
	}

	const runs = 5
	measure := func(name string, topSQL int, fn func(i int) error) {
		t.Helper()
		durations := make([]time.Duration, 0, runs)
		var lastSnap reviewSQLSnapshot
		for i := 0; i < runs; i++ {
			metrics.reset()
			started := time.Now()
			if err := fn(i); err != nil {
				t.Fatalf("%s run %d: %v", name, i, err)
			}
			durations = append(durations, time.Since(started))
			lastSnap = metrics.snapshot(topSQL)
		}
		t.Logf("%-42s median=%10s  queries=%3d  rows=%6d  sql=%10s",
			name, medianDuration(durations), lastSnap.queries, lastSnap.rows, lastSnap.queryTime)
		for _, stmt := range lastSnap.statements {
			q := stmt.query
			if len(q) > 100 {
				q = q[:100] + "..."
			}
			t.Logf("    topSQL: calls=%2d rows=%5d time=%9s  %s", stmt.queries, stmt.rows, stmt.queryTime, q)
		}
	}

	today := fixture.now.Format(time.DateOnly)
	rangeDays := func(days int) (string, string) {
		from := fixture.now.AddDate(0, 0, -days).Format(time.DateOnly)
		if from < originDate {
			from = originDate
		}
		return from, lastClosed
	}

	// 1. Overview
	measure("Overview (live)", 4, func(int) error {
		svc := newSvc()
		_, err := svc.Overview(ctx, domain.AccountFilter{})
		return err
	})

	// 2. NetWorthTrend (standalone fresh service vs after Overview on same service)
	for _, tc := range []struct {
		label string
		days  int
	}{
		{"7d", 7},
		{"30d", 30},
		{"90d", 90},
		{"180d", 180},
	} {
		from := fixture.now.AddDate(0, 0, -(tc.days - 1)).Format(time.DateOnly)
		if from < originDate {
			from = originDate
		}
		tr := domain.TrendRange(from + ":" + today)
		measure("NetWorthTrend standalone "+tc.label, 4, func(int) error {
			svc := newSvc()
			_, err := svc.NetWorthTrend(WithReadOnlyTrend(ctx), tr)
			return err
		})
		sharedSvc := newSvc()
		if _, err := sharedSvc.Overview(ctx, domain.AccountFilter{}); err != nil {
			t.Fatalf("warm overview: %v", err)
		}
		measure("NetWorthTrend after Overview "+tc.label, 4, func(int) error {
			_, err := sharedSvc.NetWorthTrend(WithReadOnlyTrend(ctx), tr)
			return err
		})
	}

	// 3. Snapshot coverage check alone
	for _, days := range []int{30, 90, 180} {
		from, to := rangeDays(days)
		svc := newSvc()
		measure(fmt.Sprintf("SnapshotCoverage %dd", days), 3, func(int) error {
			return svc.ensureSnapshotCoverage(ctx, fixture.householdID, from, to)
		})
	}

	// 4. Return Analysis (cold vs warm) & Asset Change (cold vs warm) & Asset Structure (cold vs repeat)
	for _, days := range []int{30, 90, 180} {
		from, to := rangeDays(days)
		q := domain.AnalysisQuery{
			Scope:       domain.AnalysisScope{Kind: domain.ScopeHousehold},
			From:        domain.LocalDate(from),
			To:          domain.LocalDate(to),
			Valuation:   domain.ValuationBase,
			Basis:       domain.ReturnBasisInvestment,
			IncludeCash: true,
		}
		label := func(prefix string) string {
			return prefix + " " + from + ".." + to
		}
		measure(label("ReturnCalendar cold"), 5, func(int) error {
			svc := newSvc()
			_, err := svc.ReturnCalendar(ctx, q, "", "day")
			return err
		})
		warmReturnSvc := newSvc()
		if _, err := warmReturnSvc.ReturnCalendar(ctx, q, "", "day"); err != nil {
			t.Fatalf("warm return: %v", err)
		}
		measure(label("ReturnCalendar warm"), 2, func(int) error {
			_, err := warmReturnSvc.ReturnCalendar(ctx, q, "", "day")
			return err
		})

		measure(label("AssetChange cold"), 5, func(int) error {
			svc := newSvc()
			_, err := svc.AssetChange(ctx, q)
			return err
		})

		measure(label("AssetStructure cold"), 5, func(int) error {
			svc := newSvc()
			_, err := svc.AssetStructure(ctx, q, TrendDay)
			return err
		})
		warmStructSvc := newSvc()
		if _, err := warmStructSvc.AssetStructure(ctx, q, TrendDay); err != nil {
			t.Fatalf("warm structure: %v", err)
		}
		measure(label("AssetStructure repeat"), 3, func(int) error {
			_, err := warmStructSvc.AssetStructure(ctx, q, TrendDay)
			return err
		})
	}
}
