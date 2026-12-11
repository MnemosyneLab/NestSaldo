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

// fullAnalysisFallbackRepository hides AnalysisPortfolioRepository and
// AnalysisOpeningBatchRepository so tests can differentially verify the narrow
// analysis loaders against the legacy ReadPortfolioSnapshot + LoadHistoricalSnapshotBatch path.
type fullAnalysisFallbackRepository struct {
	Repository
}

func (r *fullAnalysisFallbackRepository) SaveDailyValuationSnapshotAndMarkCompletedAtGeneration(ctx context.Context, snapshot domain.DailyValuationSnapshot, at time.Time, generation int) (bool, error) {
	return r.Repository.(GenerationAwareSnapshotRepository).SaveDailyValuationSnapshotAndMarkCompletedAtGeneration(ctx, snapshot, at, generation)
}

func (r *fullAnalysisFallbackRepository) CompleteDailySnapshotRangeAtGeneration(ctx context.Context, id domain.HouseholdID, to string, at time.Time, generation int) error {
	return r.Repository.(GenerationAwareSnapshotRepository).CompleteDailySnapshotRangeAtGeneration(ctx, id, to, at, generation)
}

func (r *fullAnalysisFallbackRepository) ReadSnapshotQuoteEvidence(ctx context.Context, h domain.HouseholdID, snapshots []domain.DailyValuationSnapshot) (domain.PortfolioSnapshot, error) {
	return r.Repository.(snapshotQuoteEvidenceRepository).ReadSnapshotQuoteEvidence(ctx, h, snapshots)
}

func (r *fullAnalysisFallbackRepository) LoadAnalysisQuoteBatch(ctx context.Context, h domain.HouseholdID, ids []domain.InstrumentID) ([]domain.InstrumentQuote, error) {
	return r.Repository.(AnalysisQuoteBatchRepository).LoadAnalysisQuoteBatch(ctx, h, ids)
}

func (r *fullAnalysisFallbackRepository) LoadAnalysisAccountSnapshots(ctx context.Context, h domain.HouseholdID, from, to time.Time, selected domain.AccountID, known []domain.AccountID) ([]domain.DailyValuationSnapshot, error) {
	return r.Repository.(AnalysisSnapshotRepository).LoadAnalysisAccountSnapshots(ctx, h, from, to, selected, known)
}

func TestAnalysisNarrowPortfolioAndOpeningBatchMatchFallback(t *testing.T) {
	// Deliberately serial because enableReviewSQLMetrics uses a global SQL stats collector.
	s, db, owner, now := overviewFixture(t)
	ctx := t.Context()

	cash := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "CNY", "100")
	broker := overviewAccount(t, s, owner, "Broker", "brokerage", "asset", "holdings", "CNY", "")
	if _, err := s.fixtureAppendAccountCashValue(ctx, broker.Account.ID, "50", "CNY", ""); err != nil {
		t.Fatal(err)
	}
	etf, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "USD ETF", Type: "etf", QuoteCurrency: "USD", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	holding, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: etf.ID.String(), Quantity: "3"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualInstrumentQuote(ctx, etf.ID, "10", "2026-08-01", false); err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualFXQuote(ctx, "USD", "CNY", "7", "2026-08-01"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureSetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOriginWithCosts(ctx, "UTC", map[domain.HoldingID]string{holding.ID: "10"}); err != nil {
		t.Fatal(err)
	}

	*now = time.Date(2026, 8, 2, 12, 0, 0, 0, time.UTC)
	if _, err := s.AppendManualInstrumentQuote(ctx, etf.ID, "11", "2026-08-02", false); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: cash.Account.HouseholdID,
		AccountID:   cash.Account.ID,
		Amount:      mustMoney(t, "25", "CNY"),
		Reason:      domain.ReasonIncome,
		EffectiveAt: *now,
	}); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 5, 12, 0, 0, 0, time.UTC)
	if err := s.ensureClosedDaySnapshots(ctx, "2026-08-01", "2026-08-04"); err != nil {
		t.Fatal(err)
	}

	metrics := enableReviewSQLMetrics(t, reviewFullPipelineFixture{db: db, dbPath: db.Path})
	sqliteRepo := sqlite.NewRepository(db)
	narrowSvc := NewService(sqliteRepo)
	narrowSvc.setClock(s.clock)
	fallbackSvc := NewService(&fullAnalysisFallbackRepository{Repository: sqliteRepo})
	fallbackSvc.setClock(s.clock)

	queries := []domain.AnalysisQuery{
		{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-01", To: "2026-08-04", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
		{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-02", To: "2026-08-04", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
		{Scope: domain.AnalysisScope{Kind: domain.ScopeAccount, ID: broker.Account.ID.String()}, From: "2026-08-01", To: "2026-08-04", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
		{Scope: domain.AnalysisScope{Kind: domain.ScopeAccount, ID: broker.Account.ID.String()}, From: "2026-08-02", To: "2026-08-04", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
	}

	for _, q := range queries {
		narrowSvc.invalidateAnalysis()
		fallbackSvc.invalidateAnalysis()
		metrics.reset()
		got, err := narrowSvc.Analyze(ctx, q)
		if err != nil {
			t.Fatalf("narrow Analyze(%+v): %v", q, err)
		}
		narrowSQL := metrics.snapshot(20)
		for _, stmt := range narrowSQL.statements {
			if strings.Contains(stmt.query, "WITH candidates AS") {
				t.Fatalf("narrow Analyze(%+v) ran latest-quote window scan: %s", q, stmt.query)
			}
		}
		want, err := fallbackSvc.Analyze(ctx, q)
		if err != nil {
			t.Fatalf("fallback Analyze(%+v): %v", q, err)
		}
		if !reflect.DeepEqual(got, want) {
			t.Fatalf("Analyze mismatch for %+v:\ngot:  %+v\nwant: %+v", q, got, want)
		}
	}
}
