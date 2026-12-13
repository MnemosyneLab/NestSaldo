package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture/repos"
)

const (
	freshnessAugust    = "month/2026-08-01/2026-08-31/"
	freshnessSeptember = "month/2026-09-01/2026-09-30/"
	freshnessOctober   = "month/2026-10-01/2026-10-31/"
)

type wantReportFreshness struct {
	id, from, reason string
}

func requireReportFreshness(t *testing.T, s *Service, expected ...wantReportFreshness) {
	t.Helper()
	list, err := s.ListWealthReports(t.Context(), "monday")
	if err != nil {
		t.Fatal(err)
	}
	rows := make(map[string]WealthReportRow)
	for _, row := range list.Rows {
		if row.Version > 0 {
			rows[row.Period.ID] = row
		}
	}
	for _, want := range expected {
		row, ok := rows[want.id]
		if !ok {
			t.Fatalf("missing published period %s", want.id)
		}
		stale := want.reason != ""
		if row.Stale != stale || row.StaleFrom != want.from || row.StaleReason != want.reason {
			t.Fatalf("list %s v%d stale=%t from=%q reason=%q, want %+v", want.id, row.Version, row.Stale, row.StaleFrom, row.StaleReason, want)
		}
		detail, err := s.ReadWealthReport(t.Context(), want.id, 0)
		if err != nil {
			t.Fatal(err)
		}
		if detail.Version != row.Version || detail.Stale != stale || detail.StaleFrom != want.from || detail.StaleReason != want.reason {
			t.Fatalf("detail %s v%d stale=%t from=%q reason=%q, want %+v", want.id, detail.Version, detail.Stale, detail.StaleFrom, detail.StaleReason, want)
		}
	}
}

func publishFreshnessReport(t *testing.T, s *Service, id string, version int, closing string) WealthReportDetail {
	t.Helper()
	result, err := s.GenerateWealthReport(t.Context(), id, false)
	if err != nil {
		t.Fatal(id, err)
	}
	if result.Version != version || result.Stale || result.StaleReason != "" || result.StaleFrom != "" {
		t.Fatalf("publication %s v%d stale=%t from=%q reason=%q, want fresh v%d", id, result.Version, result.Stale, result.StaleFrom, result.StaleReason, version)
	}
	requireWealthAmount(t, result.Balances.Household.Closing.NetWorth, "CNY", closing, "ok", false)
	return result
}

func TestWealthReportFreshnessBackfillReplayCorrectionAndUndo(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000")
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 11, 3, 10, 0, 0, 0, time.UTC)
	income := func(at time.Time, amount string) domain.MoneyAddedInput {
		return domain.MoneyAddedInput{HouseholdID: origin.HouseholdID, AccountID: bank.Account.ID,
			Amount: mustMoney(t, amount, "CNY"), Reason: domain.ReasonIncome, EffectiveAt: at}
	}
	later, err := s.RecordChange(ctx, income(time.Date(2026, 9, 18, 11, 0, 0, 0, time.UTC), "10"))
	if err != nil {
		t.Fatal(err)
	}
	publishFreshnessReport(t, s, freshnessAugust, 1, "1000")
	publishFreshnessReport(t, s, freshnessSeptember, 1, "1010")
	publishFreshnessReport(t, s, freshnessOctober, 1, "1010")
	aug := wantReportFreshness{id: freshnessAugust}
	sep := wantReportFreshness{id: freshnessSeptember}
	oct := wantReportFreshness{id: freshnessOctober}
	requireReportFreshness(t, s, aug, sep, oct)

	// Exactly midnight in Singapore. The replay updates the later event and
	// writes a current projection, neither of which moves the first affected day.
	backfill, err := s.RecordChange(ctx, income(time.Date(2026, 8, 31, 16, 0, 0, 0, time.UTC), "20"))
	if err != nil {
		t.Fatal(err)
	}
	dirtySep := wantReportFreshness{freshnessSeptember, "2026-09-01", "activity"}
	dirtyOct := wantReportFreshness{freshnessOctober, "2026-09-01", "activity"}
	requireReportFreshness(t, s, aug, dirtySep, dirtyOct)
	if _, err := s.AssetChange(ctx, WealthReportPeriod{From: "2026-09-01", To: "2026-11-02"}.query()); err != nil {
		t.Fatal(err)
	}
	// A new service must still see the affected reports after another screen
	// has repaired the entire range of dirty snapshots.
	s = NewService(repos.New(db))
	s.setClock(func() time.Time { return *now })
	requireReportFreshness(t, s, aug, dirtySep, dirtyOct)
	publishFreshnessReport(t, s, freshnessOctober, 2, "1030")
	requireReportFreshness(t, s, aug, dirtySep, oct)
	publishFreshnessReport(t, s, freshnessSeptember, 2, "1030")
	requireReportFreshness(t, s, aug, sep, oct)
	old, err := s.ReadWealthReport(ctx, freshnessSeptember, 1)
	if err != nil {
		t.Fatal(err)
	}
	if !old.Stale || old.StaleReason != "history" || old.StaleFrom != "" || old.Balances.Household.Closing.NetWorth.Amount != "1010" {
		t.Fatalf("archived v1 stale=%t from=%q reason=%q closing=%+v", old.Stale, old.StaleFrom, old.StaleReason, old.Balances.Household.Closing.NetWorth)
	}

	// A correction reuses the original effective instant for both entries.
	if _, err := s.FixChange(ctx, backfill.Activity.ID, income(*now, "30")); err != nil {
		t.Fatal(err)
	}
	requireReportFreshness(t, s, aug, dirtySep, dirtyOct)
	publishFreshnessReport(t, s, freshnessSeptember, 3, "1040")
	requireReportFreshness(t, s, aug, sep, dirtyOct)
	publishFreshnessReport(t, s, freshnessOctober, 3, "1040")
	requireReportFreshness(t, s, aug, sep, oct)

	// An ordinary undo takes effect today. The September event remains part
	// of the earlier closes and its opposite effect belongs in November.
	if _, err := s.UndoChange(ctx, later.Activity.ID); err != nil {
		t.Fatal(err)
	}
	requireReportFreshness(t, s, aug, sep, oct)
	*now = time.Date(2026, 12, 2, 10, 0, 0, 0, time.UTC)
	nov := publishFreshnessReport(t, s, "month/2026-11-01/2026-11-30/", 1, "1030")
	requireWealthAmount(t, nov.Balances.Household.Opening.NetWorth, "CNY", "1040", "ok", false)
	requireReportFreshness(t, s, aug, sep, oct)
}

func TestWealthReportFreshnessManualFXAndMixedCauses(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000")
	overviewAccount(t, s, owner, "Foreign", "bank_account", "asset", "balance", "SGD", "10")
	if _, err := s.fixtureSetFXPreference(ctx, "SGD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 11, 3, 10, 0, 0, 0, time.UTC)
	if _, err := s.AppendManualFXQuote(ctx, "SGD", "CNY", "5", "2026-08-01T12:00:00Z"); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{freshnessAugust, freshnessSeptember, freshnessOctober} {
		publishFreshnessReport(t, s, id, 1, "1050")
	}
	if _, err := s.AppendManualFXQuote(ctx, "SGD", "CNY", "6", "2026-09-30T17:00:00Z"); err != nil {
		t.Fatal(err)
	}
	aug := wantReportFreshness{id: freshnessAugust}
	sep := wantReportFreshness{id: freshnessSeptember}
	requireReportFreshness(t, s, aug, sep, wantReportFreshness{freshnessOctober, "2026-10-01", "fx"})

	// A later write can have an earlier effective date. Only October depends
	// on both changes, even though both reports saw the same journal suffix.
	if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: origin.HouseholdID, AccountID: bank.Account.ID,
		Amount: mustMoney(t, "20", "CNY"), Reason: domain.ReasonIncome, EffectiveAt: time.Date(2026, 9, 15, 10, 0, 0, 0, time.UTC)}); err != nil {
		t.Fatal(err)
	}
	mixed := wantReportFreshness{freshnessOctober, "2026-09-15", "multiple"}
	requireReportFreshness(t, s, aug, wantReportFreshness{freshnessSeptember, "2026-09-15", "activity"}, mixed)
	publishFreshnessReport(t, s, freshnessSeptember, 2, "1070")
	requireReportFreshness(t, s, aug, sep, mixed)
	updated := publishFreshnessReport(t, s, freshnessOctober, 2, "1080")
	requireWealthAmount(t, updated.Balances.Currencies[1].Change.NetWorth, "SGD", "0", "ok", false)
	requireReportFreshness(t, s, aug, sep, wantReportFreshness{id: freshnessOctober})
}

func TestWealthReportFreshnessBoundaryAndPolicy(t *testing.T) {
	stale := domain.WealthReportRecord{Stale: true, Impact: domain.WealthReportImpact{Activity: "2026-12-31", Price: "2027-01-01"}}
	for _, tc := range []struct{ end, policy, from, reason string }{
		{"2026-12-30", wealthReportPolicy, "", ""},
		{"2026-12-31", wealthReportPolicy, "2026-12-31", "activity"},
		{"2027-01-03", wealthReportPolicy, "2026-12-31", "multiple"},
		{"2026-12-30", "prior-policy", "", "policy"},
	} {
		got, from, reason := reportFreshness(stale, tc.policy, WealthReportPeriod{End: tc.end})
		if got != (tc.reason != "") || from != tc.from || reason != tc.reason {
			t.Errorf("end %s, policy %s: got %t %q %q", tc.end, tc.policy, got, from, reason)
		}
	}
}

func TestWealthReportFreshnessManualPriceAndValuation(t *testing.T) {
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000")
	asset, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Synthetic fund", Type: "etf", QuoteCurrency: "CNY", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 11, 3, 10, 0, 0, 0, time.UTC)
	publishFreshnessReport(t, s, freshnessAugust, 1, "1000")
	publishFreshnessReport(t, s, freshnessSeptember, 1, "1000")
	aug := wantReportFreshness{id: freshnessAugust}
	if _, err := s.AppendManualInstrumentQuote(ctx, asset.ID, "6", "2026-09-30T15:59:59Z", false); err != nil {
		t.Fatal(err)
	}
	requireReportFreshness(t, s, aug, wantReportFreshness{freshnessSeptember, "2026-09-30", "price"})
	// No shares held. The date made September eligible for rechecking but
	// neither the report body nor its version should change.
	if result := publishFreshnessReport(t, s, freshnessSeptember, 1, "1000"); result.Changed {
		t.Fatal("unrelated price changed report version")
	}
	if _, err := s.RecordChange(ctx, domain.ValueUpdateInput{HouseholdID: origin.HouseholdID, AccountID: bank.Account.ID, NewValue: mustMoney(t, "1200", "CNY"), Reason: domain.ReasonReconciliation, EffectiveAt: time.Date(2026, 9, 4, 17, 0, 0, 0, time.UTC)}); err != nil {
		t.Fatal(err)
	}
	requireReportFreshness(t, s, aug, wantReportFreshness{freshnessSeptember, "2026-09-05", "valuation"})
	publishFreshnessReport(t, s, freshnessSeptember, 2, "1200")
}
