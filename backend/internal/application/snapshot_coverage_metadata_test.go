package application

import (
	"context"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
)

// nonCoverageRepository hides SnapshotCoverageRepository so tests can verify
// that the narrow metadata path and the full-snapshot fallback behave identically.
type nonCoverageRepository struct {
	Repository
}

func (r *nonCoverageRepository) SaveDailyValuationSnapshotAndMarkCompletedAtGeneration(ctx context.Context, snapshot domain.DailyValuationSnapshot, at time.Time, generation int) (bool, error) {
	return r.Repository.(GenerationAwareSnapshotRepository).SaveDailyValuationSnapshotAndMarkCompletedAtGeneration(ctx, snapshot, at, generation)
}

func (r *nonCoverageRepository) CompleteDailySnapshotRangeAtGeneration(ctx context.Context, id domain.HouseholdID, to string, at time.Time, generation int) error {
	return r.Repository.(GenerationAwareSnapshotRepository).CompleteDailySnapshotRangeAtGeneration(ctx, id, to, at, generation)
}

func TestSnapshotCoverageMetadataSkipsItemHydrationAndMatchesFallback(t *testing.T) {
	// Deliberately serial because enableReviewSQLMetrics installs a global SQL stats collector.
	s, db, _, cash, instrument := legacyCoverageFixtureDays(t, 14)
	ctx := t.Context()
	householdID := cash.Account.HouseholdID

	if err := s.ensureClosedDaySnapshots(ctx, "2026-08-01", "2026-08-14"); err != nil {
		t.Fatal(err)
	}

	// Create a second revision on 2026-08-05 so latest-revision filtering is exercised.
	if _, err := s.AppendManualInstrumentQuote(ctx, instrument.ID, "99", "2026-08-05", false); err != nil {
		t.Fatal(err)
	}
	if err := s.ensureClosedDaySnapshots(ctx, "2026-08-05", "2026-08-14"); err != nil {
		t.Fatal(err)
	}

	// Verify healthy coverage check executes ZERO queries against daily_valuation_snapshot_items.
	metrics := enableReviewSQLMetrics(t, reviewFullPipelineFixture{db: db, dbPath: db.Path})
	metrics.reset()
	if err := s.ensureSnapshotCoverage(ctx, householdID, "2026-08-01", "2026-08-14"); err != nil {
		t.Fatal(err)
	}
	snap := metrics.snapshot(10)
	for _, stmt := range snap.statements {
		if strings.Contains(stmt.query, "daily_valuation_snapshot_items") {
			t.Fatalf("healthy coverage check queried snapshot items: calls=%d rows=%d sql=%s", stmt.queries, stmt.rows, stmt.query)
		}
	}

	// Differential parity check: metadata path vs fallback path across full DTOs
	// (household analysis, account-scoped analysis, history-origin start, net worth trend).
	sqliteRepo := sqlite.NewRepository(db)
	narrowSvc := NewService(sqliteRepo)
	narrowSvc.setClock(s.clock)
	fallbackSvc := NewService(&nonCoverageRepository{Repository: sqliteRepo})
	fallbackSvc.setClock(s.clock)

	queries := []domain.AnalysisQuery{
		{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-01", To: "2026-08-14", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
		{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-04", To: "2026-08-10", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
		{Scope: domain.AnalysisScope{Kind: domain.ScopeAccount, ID: cash.Account.ID.String()}, From: "2026-08-02", To: "2026-08-12", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
	}
	for _, q := range queries {
		got, err := narrowSvc.Analyze(ctx, q)
		if err != nil {
			t.Fatalf("narrow Analyze(%+v): %v", q, err)
		}
		want, err := fallbackSvc.Analyze(ctx, q)
		if err != nil {
			t.Fatalf("fallback Analyze(%+v): %v", q, err)
		}
		if !reflect.DeepEqual(got, want) {
			t.Fatalf("Analyze mismatch between narrow coverage and fallback for %+v", q)
		}
	}

	// Also verify incomplete non-funding-gap snapshot still runs only the minimal
	// DISTINCT check (no full item hydration join with accounts) and does not falsely rebuild.
	if _, err := db.SQL.ExecContext(ctx, `UPDATE daily_valuation_snapshots SET complete = 0, missing_count = 1 WHERE household_id = ? AND local_date = '2026-08-06'`, householdID.String()); err != nil {
		t.Fatal(err)
	}
	metrics.reset()
	if err := narrowSvc.ensureSnapshotCoverage(ctx, householdID, "2026-08-01", "2026-08-14"); err != nil {
		t.Fatal(err)
	}
	snap = metrics.snapshot(10)
	for _, stmt := range snap.statements {
		if strings.Contains(stmt.query, "JOIN accounts") {
			t.Fatalf("coverage check hydrated full snapshot items: %s", stmt.query)
		}
	}
}
