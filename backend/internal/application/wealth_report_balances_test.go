package application

import (
	"context"
	"errors"
	"reflect"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func wealthBalanceFixture(t *testing.T, accounts ...domain.Account) AnalysisInputs {
	t.Helper()
	id := accounts[0].HouseholdID
	input := AnalysisInputs{Origin: analysisOrigin(t, id, "UTC"), Portfolio: domain.PortfolioSnapshot{
		Household: &domain.Household{ID: id, BaseCurrency: "CNY"},
	}}
	for _, account := range accounts {
		input.Portfolio.Accounts = append(input.Portfolio.Accounts, domain.AccountRecord{Account: account})
	}
	return input
}

func wealthClose(date string, items ...domain.DailyValuationSnapshotItem) domain.DailyValuationSnapshot {
	s := analysisSnapshot(date, items...)
	s.ComponentCount = len(items)
	for _, item := range items {
		if !item.Complete {
			s.Complete = false
			s.MissingCount++
		}
	}
	return s
}

func wealthItem(a domain.Account, currency domain.CurrencyCode, native, base string) domain.DailyValuationSnapshotItem {
	return domain.DailyValuationSnapshotItem{AccountID: a.ID, NativeCurrency: currency, NativeAmount: native, BaseAmountExact: base, Complete: base != ""}
}

func wealthBalances(t *testing.T, input AnalysisInputs, to string) WealthReportBalances {
	t.Helper()
	q := analysisBaseQuery(domain.ValuationBase)
	q.To = to
	out, err := buildWealthReportBalances(t.Context(), input, q)
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func requireWealthAmount(t *testing.T, actual WealthReportAmount, currency, amount, status string, estimated bool) {
	t.Helper()
	if actual != (WealthReportAmount{Currency: currency, Amount: amount, Status: status, Estimated: estimated}) {
		t.Fatalf("got %+v, want %s %q %s estimated=%t", actual, currency, amount, status, estimated)
	}
}

func TestWealthReportBalancesNativeAndHousehold(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	bank := analysisAccount(id, "CNY", domain.TrackingBalance, domain.RoleAsset)
	foreign := analysisAccount(id, "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, bank, foreign)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(bank, "CNY", "100000", "100000"), wealthItem(foreign, "SGD", "50000", "270000")),
		wealthClose("2026-08-02", wealthItem(foreign, "SGD", "51000", "265200"), wealthItem(bank, "CNY", "105000", "105000")),
	}
	report := wealthBalances(t, input, "2026-08-02")
	if len(report.Currencies) != 2 || len(report.Sources) != 4 || len(report.Household.Trend) != 1 {
		t.Fatalf("unexpected currency or evidence count: %+v", report)
	}
	requireWealthAmount(t, report.Household.Opening.NetWorth, "CNY", "370000", "ok", false)
	requireWealthAmount(t, report.Household.Closing.NetWorth, "CNY", "370200", "ok", false)
	requireWealthAmount(t, report.Household.Change.NetWorth, "CNY", "200", "ok", false)
	requireWealthAmount(t, report.Currencies[0].Change.NetWorth, "CNY", "5000", "ok", false)
	requireWealthAmount(t, report.Currencies[1].Change.NetWorth, "SGD", "1000", "ok", false)
	if report.Currencies[0].GrowthRate == nil || *report.Currencies[0].GrowthRate != "0.05" ||
		report.Currencies[1].GrowthRate == nil || *report.Currencies[1].GrowthRate != "0.02" {
		t.Fatal("expected separate growth ratios for the two native series")
	}
	slices.Reverse(input.Snapshots)
	slices.Reverse(input.Snapshots[0].Items)
	if got := wealthBalances(t, input, "2026-08-02"); !reflect.DeepEqual(report, got) {
		t.Fatal("a different read order changed the report")
	}
	input.Snapshots[0].Items[1].BaseAmountExact = "267750"
	corrected := wealthBalances(t, input, "2026-08-02")
	requireWealthAmount(t, corrected.Household.Closing.NetWorth, "CNY", "372750", "ok", false)
	if !reflect.DeepEqual(report.Currencies, corrected.Currencies) {
		t.Fatal("pure FX correction changed native balances")
	}
}

func TestWealthReportBalancesMixedBrokerageAndEvidence(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	broker := analysisAccount(id, "SGD", domain.TrackingHoldings, domain.RoleAsset)
	input := wealthBalanceFixture(t, broker)
	instrument, holding := domain.NewInstrumentID(), domain.NewHoldingID()
	input.Portfolio.Instruments = []domain.Instrument{{ID: instrument, Name: "Synthetic equity", QuoteCurrency: "USD"}}
	price := domain.InstrumentQuote{ID: domain.NewInstrumentQuoteID(), InstrumentID: instrument, Currency: "USD", EffectiveDate: "2026-07-31"}
	fx := domain.FXQuote{ID: domain.NewFXQuoteID(), BaseCurrency: "USD", QuoteCurrency: "CNY", QuotedAt: time.Date(2026, 8, 1, 23, 0, 0, 0, time.UTC)}
	input.InstrumentQuotes, input.FXQuotes = []domain.InstrumentQuote{price}, []domain.FXQuote{fx}
	equity := wealthItem(broker, "USD", "20000", "140000")
	priceID, fxID := price.ID.String(), fx.ID.String()
	equity.HoldingID, equity.InstrumentID, equity.QuoteID, equity.FXQuoteID = &holding, &instrument, &priceID, &fxID
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01"),
		wealthClose("2026-08-02", equity, wealthItem(broker, "SGD", "10000", "52000"), wealthItem(broker, "USD", "5000", "35000")),
	}
	report := wealthBalances(t, input, "2026-08-02")
	requireWealthAmount(t, report.Household.Change.NetWorth, "CNY", "227000", "ok", false)
	requireWealthAmount(t, report.Currencies[0].Closing.Assets, "SGD", "10000", "ok", false)
	requireWealthAmount(t, report.Currencies[1].Closing.Assets, "USD", "25000", "ok", false)
	src := report.Sources[2]
	if src.AccountName != broker.Name || src.InstrumentName != "Synthetic equity" || src.HoldingID != holding.String() || src.PriceID != priceID || src.PriceDate != "2026-07-31" || src.FXID != fxID || src.FXDate != "2026-08-01" || src.Estimated || src.Reason != "" {
		t.Fatalf("missing quote provenance: %+v", src)
	}
}

func TestWealthReportBalancesPartialUsesComparableLeaves(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	a := analysisAccount(id, "CNY", domain.TrackingBalance, domain.RoleAsset)
	b := analysisAccount(id, "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, a, b)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(a, "CNY", "100", "100"), wealthItem(b, "SGD", "9", "")),
		wealthClose("2026-08-02", wealthItem(a, "CNY", "110", "110"), wealthItem(b, "SGD", "10", "50")),
	}
	report := wealthBalances(t, input, "2026-08-02")
	requireWealthAmount(t, report.Household.Opening.NetWorth, "CNY", "100", "partial", false)
	requireWealthAmount(t, report.Household.Closing.NetWorth, "CNY", "160", "ok", false)
	requireWealthAmount(t, report.Household.Change.NetWorth, "CNY", "10", "partial", false)
	requireWealthAmount(t, report.Currencies[1].Change.NetWorth, "SGD", "1", "ok", false)
	if report.Household.GrowthRate != nil || report.Currencies[1].GrowthRate == nil {
		t.Fatal("a missing exchange rate should suppress only the household growth rate")
	}
	if !slices.ContainsFunc(report.Sources, func(s WealthReportBalanceSource) bool {
		return s.Opening && s.Currency == "SGD" && s.Reason == "fx_rate" && s.NativeAmount == "9" && s.BaseAmount == ""
	}) {
		t.Fatal("missing FX evidence")
	}
	instrument, holding := domain.NewInstrumentID(), domain.NewHoldingID()
	origin := &input.Snapshots[0].Items[1]
	origin.NativeAmount, origin.InstrumentID, origin.HoldingID = "", &instrument, &holding
	ending := &input.Snapshots[1].Items[1]
	ending.InstrumentID, ending.HoldingID = &instrument, &holding
	unpriced := wealthBalances(t, input, "2026-08-02")
	requireWealthAmount(t, unpriced.Currencies[1].Opening.NetWorth, "SGD", "", "unavailable", false)
	requireWealthAmount(t, unpriced.Currencies[1].Change.Assets, "SGD", "", "unavailable", false)
	requireWealthAmount(t, unpriced.Household.Change.NetWorth, "CNY", "10", "partial", false)
	if !slices.ContainsFunc(unpriced.Sources, func(s WealthReportBalanceSource) bool { return s.Reason == "instrument_price" }) {
		t.Fatal("missing price was mistaken for zero")
	}
}

func TestWealthReportBalancesDebtNewCurrencyAndMidPeriodExit(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	card := analysisAccount(id, "CNY", domain.TrackingBalance, domain.RoleLiability)
	card.AccountType = domain.TypeCreditCard
	debt := analysisAccount(id, "AUD", domain.TrackingBalance, domain.RoleLiability)
	broker := analysisAccount(id, "SGD", domain.TrackingHoldings, domain.RoleAsset)
	input := wealthBalanceFixture(t, card, debt, broker)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(card, "CNY", "50", "50"), wealthItem(debt, "AUD", "10", "45")),
		wealthClose("2026-08-02", wealthItem(broker, "USD", "100", "730"), wealthItem(debt, "AUD", "10", "45")),
		wealthClose("2026-08-03", wealthItem(card, "CNY", "-30", "-30"), wealthItem(debt, "AUD", "15", "75"), wealthItem(broker, "SGD", "25", "130")),
	}
	activityID := domain.NewActivityID()
	input.Activities = []domain.Activity{{ID: activityID, EffectiveAt: time.Date(2026, 8, 2, 12, 0, 0, 0, time.UTC), Effects: []domain.ActivityEffect{
		analysisEffect(t, activityID, 1, broker.ID, "1", "EUR", domain.EffectAdded, domain.EffectTargetAccountCash, domain.ClassificationInternalTransfer),
		analysisEffect(t, activityID, 2, broker.ID, "1", "EUR", domain.EffectRemoved, domain.EffectTargetAccountCash, domain.ClassificationInternalTransfer),
	}}}
	report := wealthBalances(t, input, "2026-08-03")
	if len(report.Currencies) != 5 {
		t.Fatalf("expected CNY, AUD, EUR, SGD and USD: %+v", report.Currencies)
	}
	cny, aud, eur, sgd, usd := report.Currencies[0], report.Currencies[1], report.Currencies[2], report.Currencies[3], report.Currencies[4]
	requireWealthAmount(t, cny.Change.Assets, "CNY", "30", "ok", false)
	requireWealthAmount(t, cny.Change.Liabilities, "CNY", "-50", "ok", false)
	requireWealthAmount(t, cny.Change.NetWorth, "CNY", "80", "ok", false)
	requireWealthAmount(t, aud.Change.Liabilities, "AUD", "5", "ok", false)
	requireWealthAmount(t, aud.Change.NetWorth, "AUD", "-5", "ok", false)
	requireWealthAmount(t, eur.Closing.NetWorth, "EUR", "0", "ok", false)
	requireWealthAmount(t, sgd.Opening.Assets, "SGD", "0", "ok", false)
	requireWealthAmount(t, sgd.Change.Assets, "SGD", "25", "ok", false)
	requireWealthAmount(t, usd.Trend[0].Assets, "USD", "100", "ok", false)
	requireWealthAmount(t, usd.Closing.Assets, "USD", "0", "ok", false)
	requireWealthAmount(t, report.Household.Change.NetWorth, "CNY", "180", "ok", false)
	if cny.GrowthRate != nil || aud.GrowthRate != nil || sgd.GrowthRate != nil || report.Household.GrowthRate != nil {
		t.Fatal("zero or negative opening net worth must not yield a growth rate")
	}
}

func TestWealthReportBalancesReconcilePublishedEndpoints(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	a := analysisAccount(id, "CNY", domain.TrackingHoldings, domain.RoleAsset)
	b := analysisAccount(id, "CNY", domain.TrackingHoldings, domain.RoleAsset)
	input := wealthBalanceFixture(t, a, b)
	// The exact increase 0.00002 rounds to zero. Each 0.00003 fraction
	// would also round to zero if the two leaves were rounded separately.
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(a, "CNY", "1.00004", "1.00004")),
		wealthClose("2026-08-02", wealthItem(a, "CNY", "1.00003", "1.00003"), wealthItem(b, "CNY", "0.00003", "0.00003")),
	}
	out := wealthBalances(t, input, "2026-08-02")
	for _, series := range []WealthReportSeries{out.Household, out.Currencies[0]} {
		requireWealthAmount(t, series.Opening.NetWorth, "CNY", "1", "ok", false)
		requireWealthAmount(t, series.Closing.NetWorth, "CNY", "1.0001", "ok", false)
		requireWealthAmount(t, series.Change.NetWorth, "CNY", "0.0001", "ok", false)
		requireWealthAmount(t, series.Change.Assets, "CNY", "0.0001", "ok", false)
		if series.GrowthRate == nil || *series.GrowthRate != "0.0001" {
			t.Fatal("growth must use the published aggregate change")
		}
	}
	input.Snapshots[1].Items[1].BaseAmountExact = "0.00004"
	if _, err := buildWealthReportBalances(t.Context(), input, analysisBaseQuery(domain.ValuationBase)); err == nil {
		t.Fatal("inconsistent same-currency values were accepted")
	}
}

func TestWealthReportBalancesGrowthSkipsProvisionalAndAllowsLoss(t *testing.T) {
	t.Parallel()
	a := analysisAccount(domain.NewHouseholdID(), "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, a)
	reason := snapshotHistoryCoverageMissingReason
	provisional := wealthItem(a, "SGD", "15", "75")
	provisional.Complete, provisional.MissingReason = false, &reason
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(a, "SGD", "20", "100")),
		wealthClose("2026-08-03", provisional),
	}
	out := wealthBalances(t, input, "2026-08-03")
	if out.Household.GrowthRate != nil || out.Currencies[0].GrowthRate == nil || *out.Currencies[0].GrowthRate != "-0.25" {
		t.Fatal("a provisional conversion must not suppress the complete native loss across a missing day")
	}
}

func TestWealthReportBalancesPreservePrecisionAndGaps(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	a := analysisAccount(id, "SGD", domain.TrackingBalance, domain.RoleAsset)
	b := analysisAccount(id, "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, a, b)
	rate, err := domain.ParseFxRate("0.2")
	if err != nil {
		t.Fatal(err)
	}
	amount := "0.00004999"
	converted, err := domain.ConvertFXAmount(decimal.RequireFromString(amount), "SGD", "CNY", domain.FXQuote{BaseCurrency: "CNY", QuoteCurrency: "SGD", Rate: rate})
	if err != nil {
		t.Fatal(err)
	}
	provisional := wealthItem(a, "SGD", amount, converted.String())
	reason := snapshotHistoryCoverageMissingReason
	provisional.Complete, provisional.MissingReason = false, &reason
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-07-31"),
		wealthClose("2026-08-02", provisional, wealthItem(b, "SGD", amount, converted.String())),
	}
	q := analysisBaseQuery(domain.ValuationBase)
	q.From = "2026-08-01"
	out, err := buildWealthReportBalances(t.Context(), input, q)
	if err != nil {
		t.Fatal(err)
	}
	if out.Household.Opening.Date != "2026-08-01" || len(out.Household.Trend) != 2 || out.Household.Trend[0].Date != "2026-08-01" {
		t.Fatalf("starting point or closed days changed: %+v", out.Household)
	}
	requireWealthAmount(t, out.Household.Trend[0].NetWorth, "CNY", "", "unavailable", false)
	requireWealthAmount(t, out.Currencies[0].Change.NetWorth, "SGD", "0.0001", "ok", false)
	requireWealthAmount(t, out.Household.Change.NetWorth, "CNY", "0.0005", "ok", true)
	if !slices.ContainsFunc(out.Sources, func(s WealthReportBalanceSource) bool {
		return s.Date == q.From && !s.Opening && s.Reason == "snapshot"
	}) {
		t.Fatal("missing daily snapshot was not retained")
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := buildWealthReportBalances(ctx, input, q); !errors.Is(err, context.Canceled) {
		t.Fatalf("expected canceled capture, got %v", err)
	}
}

func TestWealthReportBalancesDistinguishEmptyAndMissingDays(t *testing.T) {
	t.Parallel()
	cash := analysisAccount(domain.NewHouseholdID(), "CNY", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, cash)
	input.Snapshots = []domain.DailyValuationSnapshot{wealthClose("2026-08-01"), wealthClose("2026-08-02")}
	out := wealthBalances(t, input, "2026-08-02")
	if out.Currencies == nil || out.Sources == nil || len(out.Currencies) != 0 || len(out.Sources) != 0 {
		t.Fatal("expected empty arrays for a complete empty inventory")
	}
	requireWealthAmount(t, out.Household.Change.NetWorth, "CNY", "0", "ok", false)
	input.Snapshots[1].Complete = false
	out = wealthBalances(t, input, "2026-08-02")
	requireWealthAmount(t, out.Household.Closing.Assets, "CNY", "", "unavailable", false)
	requireWealthAmount(t, out.Household.Change.NetWorth, "CNY", "", "unavailable", false)
	if len(out.Sources) != 1 || out.Sources[0].Reason != "snapshot" {
		t.Fatal("expected a missing snapshot issue")
	}
	input.Snapshots[1].ComponentCount = 1
	if _, err := buildWealthReportBalances(t.Context(), input, analysisBaseQuery(domain.ValuationBase)); err == nil {
		t.Fatal("a truncated inventory cannot be treated as a complete zero")
	}
}

func TestWealthReportBalancesIntradayHoldingWithoutClosingExposure(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	broker := analysisAccount(id, "SGD", domain.TrackingHoldings, domain.RoleAsset)
	excluded := analysisAccount(id, "AUD", domain.TrackingHoldings, domain.RoleAsset)
	excluded.IncludeInNetWorth = false
	input := wealthBalanceFixture(t, broker, excluded)
	input.Snapshots = []domain.DailyValuationSnapshot{wealthClose("2026-08-01"), wealthClose("2026-08-02")}
	instrument, holding := domain.NewInstrumentID(), domain.NewHoldingID()
	input.Portfolio.Holdings = []domain.Holding{{ID: holding, AccountID: broker.ID, InstrumentID: instrument}}
	input.Portfolio.Instruments = []domain.Instrument{{ID: instrument, QuoteCurrency: "USD"}}
	quantity, err := domain.ParseQuantity("1")
	if err != nil {
		t.Fatal(err)
	}
	activity := domain.NewActivityID()
	input.Activities = []domain.Activity{{ID: activity, EffectiveAt: time.Date(2026, 8, 2, 12, 0, 0, 0, time.UTC), Effects: []domain.ActivityEffect{
		{HoldingID: &holding, InstrumentID: &instrument, Quantity: &quantity, Direction: domain.EffectAdded, Target: domain.EffectTargetHoldingQuantity},
		{HoldingID: &holding, InstrumentID: &instrument, Quantity: &quantity, Direction: domain.EffectRemoved, Target: domain.EffectTargetHoldingQuantity},
		analysisEffect(t, activity, 3, excluded.ID, "1", "AUD", domain.EffectAdded, domain.EffectTargetAccountCash, domain.ClassificationInternalTransfer),
	}}}
	out := wealthBalances(t, input, "2026-08-02")
	if len(out.Currencies) != 1 {
		t.Fatalf("expected only the instrument's quote currency, got %+v", out.Currencies)
	}
	requireWealthAmount(t, out.Currencies[0].Closing.NetWorth, "USD", "0", "ok", false)
}

func TestWealthReportBalancesCapturedHistoryIncludesArchivedAccount(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	cash := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "SGD", "50")
	debt := overviewAccount(t, s, owner, "Loan", "loan", "liability", "balance", "CNY", "20")
	if _, err := s.fixtureSetFXPreference(ctx, "SGD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	if _, err := s.AppendManualFXQuote(ctx, "SGD", "CNY", "5", "2026-08-02T08:00:00Z"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: origin.HouseholdID, AccountID: cash.Account.ID,
		Amount: mustMoney(t, "10", "SGD"), Reason: domain.ReasonIncome, EffectiveAt: *now}); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	if err := s.fixtureArchiveAccount(ctx, debt.Account.ID, true); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	query := analysisBaseQuery(domain.ValuationBase)
	query.From, query.To = "2026-08-01", "2026-08-03"
	capture := func() WealthReportBalances {
		input, err := s.analysisService().loadInputs(ctx, query)
		if err != nil {
			t.Fatal(err)
		}
		out, err := buildWealthReportBalances(ctx, input, query)
		if err != nil {
			t.Fatal(err)
		}
		return out
	}
	out := capture()
	requireWealthAmount(t, out.Household.Opening.NetWorth, "CNY", "-20", "partial", false)
	requireWealthAmount(t, out.Household.Trend[1].NetWorth, "CNY", "280", "ok", false)
	requireWealthAmount(t, out.Household.Closing.NetWorth, "CNY", "300", "ok", false)
	requireWealthAmount(t, out.Currencies[1].Change.NetWorth, "SGD", "10", "ok", false)
	if !reflect.DeepEqual(out, capture()) {
		t.Fatal("replaying an unchanged starting point changed the evidence")
	}
}

func TestWealthReportBalancesConfirmedManualPriceWithUnverifiedFX(t *testing.T) {
	id := domain.NewHouseholdID()
	broker := analysisAccount(id, "SGD", domain.TrackingHoldings, domain.RoleAsset)
	input := wealthBalanceFixture(t, broker)
	instrument, holding := domain.NewInstrumentID(), domain.NewHoldingID()
	price := domain.InstrumentQuote{ID: domain.NewInstrumentQuoteID(), InstrumentID: instrument, Currency: "SGD", SourceKind: domain.QuoteSourceManual, EffectiveDate: "2026-08-01"}
	fx := domain.FXQuote{ID: domain.NewFXQuoteID(), BaseCurrency: "SGD", QuoteCurrency: "CNY", EffectiveDate: "2026-08-01", SourceKind: domain.QuoteSourceProvider}
	input.InstrumentQuotes, input.FXQuotes = []domain.InstrumentQuote{price}, []domain.FXQuote{fx}
	priceID, fxID, reason := price.ID.String(), fx.ID.String(), snapshotHistoryCoverageMissingReason
	opening := wealthItem(broker, "SGD", "100", "500")
	opening.HoldingID, opening.InstrumentID, opening.QuoteID, opening.FXQuoteID = &holding, &instrument, &priceID, &fxID
	closing := opening
	closing.Complete, closing.MissingReason = false, &reason
	input.Snapshots = []domain.DailyValuationSnapshot{wealthClose("2026-08-01", opening), wealthClose("2026-08-02", closing)}
	report := wealthBalances(t, input, "2026-08-02")
	requireWealthAmount(t, report.Household.Closing.NetWorth, "CNY", "500", "ok", true)
	requireWealthAmount(t, report.Currencies[0].Closing.NetWorth, "SGD", "100", "ok", false)
	if report.Household.GrowthRate != nil || report.Currencies[0].GrowthRate == nil || *report.Currencies[0].GrowthRate != "0" {
		t.Fatal("unverified FX must not affect the native growth rate")
	}
	input.InstrumentQuotes[0].SourceKind = domain.QuoteSourceProvider
	ambiguous := wealthBalances(t, input, "2026-08-02")
	requireWealthAmount(t, ambiguous.Currencies[0].Closing.NetWorth, "SGD", "100", "ok", true)
}

func TestWealthReportBalancesSkipsNonexistentCivilDate(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	bank := analysisAccount(id, "CNY", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, bank)
	input.Origin.Timezone = "Pacific/Apia"
	input.Origin.StartedAt = time.Date(2011, 12, 20, 0, 0, 0, 0, time.UTC)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2011-12-28", wealthItem(bank, "CNY", "100", "100")),
		wealthClose("2011-12-29", wealthItem(bank, "CNY", "110", "110")),
		// Pacific/Apia skipped 2011-12-30 entirely when crossing the International Date Line.
		wealthClose("2011-12-31", wealthItem(bank, "CNY", "125", "125")),
	}
	query := analysisBaseQuery(domain.ValuationBase)
	query.From, query.To = "2011-12-29", "2011-12-31"
	report, err := buildWealthReportBalances(t.Context(), input, query)
	if err != nil {
		t.Fatal(err)
	}
	if len(report.Household.Trend) != 3 {
		t.Fatalf("expected 3 aligned trend slots, got %d", len(report.Household.Trend))
	}
	if report.Household.Trend[1].Date != "2011-12-30" || report.Household.Trend[1].NetWorth.Status != string(domain.CompletenessUnavailable) {
		t.Fatalf("expected skipped date slot to remain aligned and unavailable, got %+v", report.Household.Trend[1])
	}
	requireWealthAmount(t, report.Household.Opening.NetWorth, "CNY", "100", "ok", false)
	requireWealthAmount(t, report.Household.Closing.NetWorth, "CNY", "125", "ok", false)
	requireWealthAmount(t, report.Household.Change.NetWorth, "CNY", "25", "ok", false)
	for _, src := range report.Sources {
		if src.Reason == "snapshot" {
			t.Fatalf("nonexistent civil date produced phantom missing-snapshot source: %+v", src)
		}
	}
}
