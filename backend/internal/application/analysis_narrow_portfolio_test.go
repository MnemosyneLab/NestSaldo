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

	// Imported observations may have been recorded well after their effective
	// instant. Exercise both sides of the immutable origin's cutoff.
	origin, err := s.HistoryOrigin(ctx)
	if err != nil || origin == nil {
		t.Fatalf("history origin missing: %v", err)
	}
	for _, price := range []struct {
		value string
		at    time.Time
	}{{"12", origin.StartedAt}, {"999", origin.StartedAt.Add(time.Nanosecond)}} {
		quoted := origin.StartedAt.AddDate(0, 0, 3).Format(time.RFC3339Nano)
		if _, err := db.SQL.ExecContext(ctx, `INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,
 quoted_at,created_at,observation_kind,value_effective_at) VALUES(?,?,?,'USD','manual','manual',?,?,'manual',?)`,
			domain.NewInstrumentQuoteID().String(), etf.ID.String(), price.value, quoted, quoted, price.at.In(time.FixedZone("import", 8*60*60)).Format(time.RFC3339Nano)); err != nil {
			t.Fatal(err)
		}
	}
	// Exercise both unstamped legacy lookups and an invalid non-nil stamp.
	if _, err := db.SQL.ExecContext(ctx, `UPDATE daily_valuation_snapshot_items SET quote_id=NULL, fx_quote_id=NULL
 WHERE instrument_id=? AND snapshot_id IN (SELECT id FROM daily_valuation_snapshots WHERE local_date='2026-08-02')`, etf.ID.String()); err != nil {
		t.Fatal(err)
	}
	if _, err := db.SQL.ExecContext(ctx, `UPDATE daily_valuation_snapshot_items SET quote_id=?
 WHERE instrument_id=? AND snapshot_id IN (SELECT id FROM daily_valuation_snapshots WHERE local_date='2026-08-03')`,
		domain.NewInstrumentQuoteID().String(), etf.ID.String()); err != nil {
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
	accountFilter := queries[1]
	accountFilter.Filters.AccountID = &broker.Account.ID
	instrumentFilter := queries[0]
	instrumentFilter.Filters.InstrumentID = &etf.ID
	currencyScope := queries[2]
	currencyScope.Scope = domain.AnalysisScope{Kind: domain.ScopeCurrency, ID: "USD"}
	queries = append(queries, accountFilter, instrumentFilter, currencyScope)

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
