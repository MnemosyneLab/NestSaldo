package application

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func TestAssetChangesCalendarUsesRollingLocalRangeAndInclusivePresets(t *testing.T) {
	t.Parallel()
	origin := domain.HistoryOrigin{Timezone: "Pacific/Kiritimati", StartedAt: time.Date(2025, 1, 2, 22, 0, 0, 0, time.UTC)}
	for _, tc := range []struct {
		now                                  time.Time
		today, last, defaultFrom, monthStart string
	}{
		{time.Date(2026, 3, 30, 10, 0, 0, 0, time.UTC), "2026-03-31", "2026-03-30", "2026-03-01", "2026-03-01"},
		{time.Date(2026, 3, 31, 10, 0, 0, 0, time.UTC), "2026-04-01", "2026-03-31", "2026-03-02", "2026-03-01"},
		{time.Date(2026, 5, 31, 9, 59, 59, 0, time.UTC), "2026-05-31", "2026-05-30", "2026-05-01", "2026-05-01"},
	} {
		t.Run(tc.today, func(t *testing.T) {
			result, err := assetChangesCalendar(origin, tc.now)
			if err != nil {
				t.Fatal(err)
			}
			if result.Today != tc.today || result.LastClosedDate != tc.last || result.DefaultFrom != tc.defaultFrom ||
				result.MaxDays != 36_600 || len(result.Presets) != 7 {
				t.Fatalf("calendar: %+v", result)
			}
			if result.Presets[0] != (AssetChangesPreset{Key: "1d", From: tc.last, To: tc.last}) ||
				result.Presets[2] != (AssetChangesPreset{Key: "1m", From: tc.monthStart, To: tc.last}) ||
				result.Presets[6] != (AssetChangesPreset{Key: "all", From: "2025-01-03", To: tc.last}) {
				t.Fatalf("presets: %+v", result.Presets)
			}
			if result.DefaultTo != tc.last {
				t.Fatalf("default range: %+v", result)
			}
		})
	}
	apia := domain.HistoryOrigin{Timezone: "Pacific/Apia", StartedAt: time.Date(2011, 12, 15, 22, 0, 0, 0, time.UTC)}
	opening, err := assetChangesOpening(apia, domain.AnalysisQuery{From: "2011-12-31", To: "2011-12-31"})
	if err != nil || opening.OpeningDate != "2011-12-29" || opening.OpeningBasis != "closed_day" {
		t.Fatalf("previous actual day across date-line change: %+v, %v", opening, err)
	}
}

func TestAssetChangesCalendarUsesLatestCompleteSnapshot(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Household cash", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 4)
	before, err := s.AssetChangesCalendar(ctx)
	if err != nil || before.DefaultFrom != "2026-08-01" || before.DefaultTo != "2026-08-04" {
		t.Fatalf("missing snapshot fallback: %+v, %v", before, err)
	}
	if _, err := s.RebuildHistoricalSnapshots(ctx, "2026-08-01", "2026-08-03"); err != nil {
		t.Fatal(err)
	}
	// Simulate a saved day with missing valuation inputs.
	if _, err := db.SQL.ExecContext(ctx, `
		UPDATE daily_valuation_snapshots SET complete = 0 WHERE local_date = '2026-08-03'
	`); err != nil {
		t.Fatal(err)
	}
	calendar, err := s.AssetChangesCalendar(ctx)
	if err != nil || calendar.DefaultFrom != "2026-08-01" || calendar.DefaultTo != "2026-08-02" ||
		calendar.LastClosedDate != "2026-08-04" || calendar.Presets[0].To != "2026-08-04" {
		t.Fatalf("complete endpoint with unchanged closed bounds: %+v, %v", calendar, err)
	}
	if _, err := db.SQL.ExecContext(ctx, `
		UPDATE history_snapshot_state SET dirty_from = '2026-08-02', dirty_to = NULL,
		    input_generation = input_generation + 1
	`); err != nil {
		t.Fatal(err)
	}
	dirty, err := s.AssetChangesCalendar(ctx)
	if err != nil || dirty.DefaultTo != "2026-08-01" {
		t.Fatalf("stale snapshot selected: %+v, %v", dirty, err)
	}
}

func TestNativeAssetChangesWaterfallUsesKnownPublishedAmounts(t *testing.T) {
	t.Parallel()
	money := func(amount int64) *domain.SignedMoney { return signedPointer(decimal.NewFromInt(amount), "CNY") }
	result := AssetChangeResult{
		AnalysisAvailability: AnalysisAvailability{Available: true, Status: domain.CompletenessOK},
		Summary:              AssetChangeSummary{Change: money(70)},
		Waterfall: []AssetChangeRow{
			{Bucket: domain.BucketExternalFlow, Amount: money(20)}, {Bucket: domain.BucketPriceChange, Amount: money(20)},
			{Bucket: domain.BucketFXImpact, Amount: money(34)}, {Bucket: domain.BucketFee, Amount: money(-1)},
		},
	}
	total, gap, reconciled := assetWaterfallTotals(result, true)
	if total == nil || total.CanonicalAmount() != "73" || gap == nil || gap.CanonicalAmount() != "-3" || reconciled {
		t.Fatalf("mismatch must remain visible: total=%v gap=%v reconciled=%v", total, gap, reconciled)
	}
	result.Waterfall = append(result.Waterfall, AssetChangeRow{Bucket: domain.BucketResidual, Amount: money(-3)})
	total, gap, reconciled = assetWaterfallTotals(result, true)
	if total == nil || total.CanonicalAmount() != "70" || gap == nil || !gap.Amount().IsZero() || !reconciled {
		t.Fatalf("explicit residual participates in reconciliation: total=%v gap=%v reconciled=%v", total, gap, reconciled)
	}
	result.Waterfall = append(result.Waterfall, AssetChangeRow{Bucket: domain.BucketIncome})
	if _, _, reconciled := assetWaterfallTotals(result, true); reconciled {
		t.Fatal("an unknown component amount prevents reconciliation")
	}
	result.Summary.Change = money(0)
	result.Waterfall = nil
	total, gap, reconciled = assetWaterfallTotals(result, true)
	if total == nil || !total.Amount().IsZero() || gap == nil || !gap.Amount().IsZero() || !reconciled {
		t.Fatalf("zero period should be proven: total=%v gap=%v reconciled=%v", total, gap, reconciled)
	}
	result.Summary.Change = money(10)
	total, gap, reconciled = assetWaterfallTotals(result, true)
	if total == nil || !total.Amount().IsZero() || gap == nil || gap.CanonicalAmount() != "10" || reconciled {
		t.Fatalf("positive change with no drivers: total=%v gap=%v reconciled=%v", total, gap, reconciled)
	}
	if total, gap, reconciled := assetWaterfallTotals(result, false); total != nil || gap != nil || reconciled {
		t.Fatalf("incomplete boundary produced a gap: total=%v gap=%v reconciled=%v", total, gap, reconciled)
	}
	result.Summary.Change = money(0)
	result.Status = domain.CompletenessPartial
	total, gap, reconciled = assetWaterfallTotals(result, true)
	if total != nil || gap != nil || reconciled {
		t.Fatalf("partial period must not infer zero: total=%v gap=%v reconciled=%v", total, gap, reconciled)
	}
}

func TestAssetChangesCrossCurrencyTransferKeepsUnattributedDifference(t *testing.T) {
	t.Parallel()
	for _, scenario := range []string{"transfer", "fee", "undo", "conversion"} {
		t.Run(scenario, func(t *testing.T) {
			ctx := t.Context()
			f := newAccountingGainFixtureCurrency(t, "0", "1", "USD")
			f.now = f.now.AddDate(0, 0, 1)
			sent, received := mustMoney(t, "100", "USD"), mustMoney(t, "590", "CNY")
			src, dst := f.accounts[0].Account.ID, f.accounts[1].Account.ID
			move := domain.CashTransferInput{HouseholdID: f.boot.Household.ID, FromAccountID: src, ToAccountID: dst,
				Sent: sent, Received: received, EffectiveAt: f.now}
			if scenario == "fee" {
				fee := mustMoney(t, "1", "USD")
				move.Fee = &fee
			}
			var command any = move
			if scenario == "conversion" {
				command = domain.FXConversionInput{HouseholdID: move.HouseholdID, AccountID: src, Sold: sent, Bought: received, EffectiveAt: f.now}
			}
			saved, err := f.service.RecordChange(ctx, command)
			if err != nil {
				t.Fatal(err)
			}
			f.now = f.now.Add(time.Hour)
			if scenario == "undo" {
				if _, err := f.service.UndoChange(ctx, saved.Activity.ID); err != nil {
					t.Fatal(err)
				}
			}
			if _, err := f.service.AppendManualFXQuote(ctx, "USD", "CNY", "6", f.now.Format(time.RFC3339)); err != nil {
				t.Fatal(err)
			}
			f.now = f.now.AddDate(0, 0, 1)
			query := domain.AnalysisQuery{From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase,
				Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, Basis: domain.ReturnBasisInvestment, IncludeCash: true}
			check := func(change, total, gap string) {
				t.Helper()
				got, err := f.service.NativeAssetChange(ctx, query)
				if err != nil {
					t.Fatal(err)
				}
				if got.Status != domain.CompletenessOK || got.Summary.Change == nil || got.Summary.Change.CanonicalAmount() != change ||
					got.AttributedTotal == nil || got.AttributedTotal.CanonicalAmount() != total ||
					got.AttributionGap == nil || got.AttributionGap.CanonicalAmount() != gap || got.WaterfallReconciles != (gap == "0") {
					t.Errorf("%+v: change=%v total=%v gap=%v reconciled=%v", query.Scope, got.Summary.Change, got.AttributedTotal, got.AttributionGap, got.WaterfallReconciles)
				}
			}
			switch scenario {
			case "transfer":
				check("-10", "0", "-10")
				trend, err := f.service.ReturnTrend(ctx, query, ReturnTrendLinkedRate)
				if err != nil || trend.Amount == nil || !trend.Amount.Amount().IsZero() {
					t.Fatalf("cross-account difference counted as investment return: %v, %v", trend.Amount, err)
				}
				query.Scope = domain.AnalysisScope{Kind: domain.ScopeAccount, ID: src.String()}
				check("-600", "-600", "0")
				query.Scope.ID = dst.String()
				check("590", "590", "0")
			case "fee":
				check("-16", "-6", "-10")
			case "undo":
				check("0", "0", "0")
			case "conversion":
				check("-10", "-10", "0")
			}
		})
	}
}

func TestNativeAssetChangesReusesClosedAnalysisAndExactActivityReferences(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	account := overviewAccount(t, s, owner, "Household cash", "bank_account", "asset", "balance", "CNY", "100")
	origin, err := s.CaptureSyntheticOrigin(ctx, "UTC")
	if err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	recorded, err := s.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: origin.HouseholdID, AccountID: account.Account.ID, Amount: mustMoney(t, "20", "CNY"),
		Reason: domain.ReasonOther, EffectiveAt: *now,
	})
	if err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-01", To: "2026-08-02",
		Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true}
	before, err := s.repository.ListActivitiesUntil(ctx, origin.HouseholdID, *now)
	if err != nil {
		t.Fatal(err)
	}
	snapshots, err := s.repository.ListDailyValuationSnapshots(ctx, origin.HouseholdID, time.Time{}, time.Time{})
	if err != nil || len(snapshots) != 0 {
		t.Fatalf("fixture has unexpected snapshots: %d %v", len(snapshots), err)
	}
	if _, err := s.AssetTrend(ctx, query, "invalid", TrendNetWorth); err == nil {
		t.Fatal("invalid trend options were accepted")
	}
	snapshots, err = s.repository.ListDailyValuationSnapshots(ctx, origin.HouseholdID, time.Time{}, time.Time{})
	if err != nil || len(snapshots) != 0 {
		t.Fatalf("invalid query rebuilt snapshots: %d %v", len(snapshots), err)
	}
	result, err := s.NativeAssetChange(ctx, query)
	if err != nil {
		t.Fatal(err)
	}
	if result.OpeningBasis != "starting_point" || result.OpeningDate != "" || result.From != query.From || result.To != query.To ||
		result.Summary.Change == nil || result.Summary.Change.CanonicalAmount() != "20" || !result.WaterfallReconciles ||
		result.AttributedTotal == nil || result.AttributedTotal.CanonicalAmount() != "20" {
		t.Fatalf("native summary: %+v", result)
	}
	snapshots, err = s.repository.ListDailyValuationSnapshots(ctx, origin.HouseholdID, time.Time{}, time.Time{})
	if err != nil || len(snapshots) != 2 {
		t.Fatalf("expected successful local derived cache: %d %v", len(snapshots), err)
	}
	after, err := s.repository.ListActivitiesUntil(ctx, origin.HouseholdID, *now)
	if err != nil || !reflect.DeepEqual(before, after) {
		t.Fatalf("analysis changed ledger facts: %v", err)
	}
	if _, err := db.SQL.ExecContext(ctx, `PRAGMA query_only=ON`); err != nil {
		t.Fatal(err)
	}
	legacy, err := s.AssetChange(ctx, query)
	if err != nil || !reflect.DeepEqual(legacy, result.AssetChangeResult) {
		t.Fatalf("native and existing projection differed: %v", err)
	}
	driver, evidence, err := s.NativeAssetDriverDetail(ctx, query, string(domain.BucketExternalFlow))
	if err != nil || len(driver.ByAccount) != 1 || len(evidence.ActivityRefs) != 1 || len(evidence.ComponentDays) != 1 {
		t.Fatalf("native driver: %+v %+v %v", driver, evidence, err)
	}
	ref, day := evidence.ActivityRefs[0], evidence.ComponentDays[0]
	if ref.ActivityID != recorded.Activity.ID.String() || ref.AccountID != account.Account.ID.String() ||
		day.AccountID != ref.AccountID || day.Date != "2026-08-02" || ref.Date != day.Date ||
		day.Amount.CanonicalAmount() != "20" || ref.Amount.CanonicalAmount() != "20" {
		t.Fatalf("native driver references: %+v %+v", ref, day)
	}
}
