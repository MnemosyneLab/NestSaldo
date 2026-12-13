package application

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func nativeWealthCapture(t *testing.T, s *Service, q domain.AnalysisQuery) []WealthReportNativeAnalysis {
	t.Helper()
	input, err := s.analysisService().loadInputs(t.Context(), q)
	if err != nil {
		t.Fatal(err)
	}
	balances, err := buildWealthReportBalances(t.Context(), input, q)
	if err != nil {
		t.Fatal(err)
	}
	history, err := s.reportAccountHistory(t.Context(), input)
	if err != nil {
		t.Fatal(err)
	}
	loc, err := displayLedgerLocation(&input.Origin)
	if err != nil {
		t.Fatal(err)
	}
	scope := history.analysisScope(input, WealthReportPeriod{From: q.From, To: q.To}, loc)
	out, err := buildWealthReportNative(t.Context(), input, q, balances, scope)
	if err != nil {
		t.Fatal(err)
	}
	again, err := buildWealthReportBalances(t.Context(), input, q)
	if err != nil || !reflect.DeepEqual(balances, again) {
		t.Fatal("native projections changed the original household evidence", err)
	}
	if len(out) != len(balances.Currencies) {
		t.Fatal("currency series missing from native analysis")
	}
	for i, v := range out {
		if v.Currency != balances.Currencies[i].Currency || v.Analysis.Drivers == nil || v.Analysis.Exchanges == nil {
			t.Fatalf("invalid native row %+v", v)
		}
	}
	return out
}

func requireNativeWealthDrivers(t *testing.T, row WealthReportNativeAnalysis, currency, total string, want map[string]string) {
	t.Helper()
	a := row.Analysis
	if row.Currency != currency || a.Status != domain.CompletenessOK || a.ResidualIssueCount != 0 ||
		a.AttributionGap == nil || a.AttributionGap.Amount != "0" || a.AttributedTotal == nil || a.AttributedTotal.Amount != total {
		t.Fatalf("incorrect native attribution in %s: %+v", currency, a)
	}
	got := make(map[string]string)
	for _, v := range a.Drivers {
		if v.Money == nil || v.Money.Currency.String() != currency || got[v.Key] != "" {
			t.Fatalf("missing, duplicate or converted driver %+v", v)
		}
		got[v.Key] = v.Money.Amount
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("%s drivers %+v, want %+v", currency, got, want)
	}
}

func TestWealthReportNativeRecordedCashAndExchangesWithoutFX(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, clock := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "SGD", "500")
	broker, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Broker", AccountType: "brokerage", BalanceSheetRole: "asset",
		TrackingMode: "holdings", DefaultCurrency: "CNY", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{owner}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureAppendAccountCashValue(ctx, broker.Account.ID, "1000", "CNY", "2026-08-01"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureSetFXPreference(ctx, "SGD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	h := origin.HouseholdID
	*clock = clock.AddDate(0, 0, 1)
	record := func(command any) domain.ActivityID {
		t.Helper()
		saved, err := s.RecordChange(ctx, command)
		if err != nil {
			t.Fatal(err)
		}
		*clock = clock.Add(time.Minute)
		return saved.Activity.ID
	}
	record(domain.MoneyAddedInput{HouseholdID: h, AccountID: bank.Account.ID, Amount: mustMoney(t, "200", "SGD"), Reason: domain.ReasonIncome, EffectiveAt: *clock})
	record(domain.MoneyRemovedInput{HouseholdID: h, AccountID: bank.Account.ID, Amount: mustMoney(t, "50", "SGD"), Reason: domain.ReasonExpense, EffectiveAt: *clock})
	record(domain.MoneyAddedInput{HouseholdID: h, AccountID: bank.Account.ID, Amount: mustMoney(t, "5", "SGD"), Reason: domain.ReasonInterest, EffectiveAt: *clock})
	// The external contribution and the outgoing leg cancel in the ordinary
	// net flow bucket. Both must remain visible after the currency split.
	record(domain.MoneyAddedInput{HouseholdID: h, AccountID: broker.Account.ID, Amount: mustMoney(t, "530", "CNY"), Reason: domain.ReasonContribution, EffectiveAt: *clock})
	fee := mustMoney(t, "1", "CNY")
	exchange := record(domain.FXConversionInput{HouseholdID: h, AccountID: broker.Account.ID, Sold: mustMoney(t, "530", "CNY"),
		Bought: mustMoney(t, "100", "SGD"), Fee: &fee, EffectiveAt: *clock})
	transfer := mustMoney(t, "20", "SGD")
	record(domain.CashTransferInput{HouseholdID: h, FromAccountID: bank.Account.ID, ToAccountID: broker.Account.ID,
		Sent: transfer, Received: transfer, EffectiveAt: *clock})
	*clock = clock.AddDate(0, 0, 1)
	q := analysisBaseQuery(domain.ValuationBase)
	out := nativeWealthCapture(t, s, q)
	if len(out) != 2 {
		t.Fatalf("unexpected native rows %+v", out)
	}
	requireNativeWealthDrivers(t, out[0], "CNY", "-1", map[string]string{"external_flow": "530", "fx_out": "-530", "fee": "-1"})
	requireNativeWealthDrivers(t, out[1], "SGD", "255", map[string]string{"income": "200", "spending": "-50", "dividend_interest": "5", "fx_in": "100"})
	cny, sgd := out[0].Analysis, out[1].Analysis
	if len(sgd.Exchanges) != 1 || sgd.Exchanges[0].ActivityID != exchange.String() || !reflect.DeepEqual(cny.Exchanges, sgd.Exchanges) ||
		cny.InvestmentReturn == nil || cny.InvestmentReturn.Amount != "0" || cny.Savings == nil || cny.Savings.Amount != "0" {
		t.Fatalf("unexpected exchange or CNY result %+v", cny)
	}
	if sgd.SavingsRate == nil || *sgd.SavingsRate != "0.75" || sgd.Income == nil || sgd.Income.Amount != "200" || sgd.Income.Currency != "SGD" || sgd.Expenses == nil || sgd.Expenses.Amount != "50" ||
		sgd.Savings == nil || sgd.Savings.Amount != "150" || sgd.Savings.Currency != "SGD" || sgd.InvestmentReturn == nil || sgd.InvestmentReturn.Amount != "5" ||
		sgd.InvestmentReturn.Currency != "SGD" || sgd.ReturnStatus != domain.CompletenessOK || sgd.RatedDays != 1 || sgd.ReturnRate == nil {
		t.Fatalf("recorded cash and investment interest must remain separate %+v", sgd)
	}
	if _, err := s.AppendManualFXQuote(ctx, "SGD", "CNY", "5.20", "2026-08-01T12:00:00Z"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualFXQuote(ctx, "SGD", "CNY", "5.40", "2026-08-02T10:00:00Z"); err != nil {
		t.Fatal(err)
	}
	if withRates := nativeWealthCapture(t, s, q); !reflect.DeepEqual(out, withRates) {
		t.Fatalf("adding household FX changed native facts: %+v vs %+v", out, withRates)
	}
	if _, err := s.UndoChange(ctx, exchange); err != nil {
		t.Fatal(err)
	}
	*clock = clock.AddDate(0, 0, 1)
	q.From, q.To = "2026-08-03", "2026-08-03"
	undo := nativeWealthCapture(t, s, q)
	requireNativeWealthDrivers(t, undo[0], "CNY", "531", map[string]string{"fx_in": "530", "fee": "1"})
	requireNativeWealthDrivers(t, undo[1], "SGD", "-100", map[string]string{"fx_out": "-100"})
	if len(undo[0].Analysis.Exchanges) != 1 || undo[0].Analysis.Exchanges[0].Fee == nil || undo[0].Analysis.Exchanges[0].Fee.Amount != "-1" {
		t.Fatal("missing refund evidence on a reversal of a prior-period conversion")
	}
}

func TestWealthReportNativeForeignPriceReturnWithoutFX(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, clock := overviewFixture(t)
	broker, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Broker", AccountType: "brokerage", BalanceSheetRole: "asset",
		TrackingMode: "holdings", DefaultCurrency: "SGD", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{owner}})
	if err != nil {
		t.Fatal(err)
	}
	fund, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Fund", Type: "etf", QuoteCurrency: "USD", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: fund.ID.String(), Quantity: "2"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualInstrumentQuote(ctx, fund.ID, "10", "2026-08-01T12:00:00Z", false); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	*clock = clock.AddDate(0, 0, 1)
	if _, err := s.AppendManualInstrumentQuote(ctx, fund.ID, "13", "2026-08-02T12:00:00Z", false); err != nil {
		t.Fatal(err)
	}
	*clock = clock.AddDate(0, 0, 1)
	rows := nativeWealthCapture(t, s, analysisBaseQuery(domain.ValuationBase))
	for _, row := range rows {
		if row.Currency != "USD" {
			continue
		}
		requireNativeWealthDrivers(t, row, "USD", "6", map[string]string{"price_change": "6"})
		a := row.Analysis
		if a.InvestmentReturn == nil || a.InvestmentReturn.Currency != "USD" || a.InvestmentReturn.Amount != "6" ||
			a.ReturnRate == nil || *a.ReturnRate != "0.3" || a.ReturnStatus != domain.CompletenessOK || a.Savings == nil || a.Savings.Amount != "0" {
			t.Fatalf("missing native price return %+v", a)
		}
		return
	}
	t.Fatal("the broker default currency replaced the holding denomination")
}

func TestWealthReportNativeSavingsAndGapsStayWithinCurrency(t *testing.T) {
	t.Parallel()
	h := domain.NewHouseholdID()
	bank := analysisAccount(h, "SGD", domain.TrackingBalance, domain.RoleAsset)
	broker := analysisAccount(h, "USD", domain.TrackingHoldings, domain.RoleAsset)
	closed := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	closed.ArchivedAt = new(time.Date(2026, 8, 4, 0, 0, 0, 0, time.UTC))
	input := wealthBalanceFixture(t, bank, broker, closed)
	instrument, holding := domain.NewInstrumentID(), domain.NewHoldingID()
	input.Portfolio.Instruments = []domain.Instrument{{ID: instrument, Type: domain.InstrumentStock, QuoteCurrency: "USD"}}
	input.Portfolio.Holdings = []domain.Holding{{ID: holding, InstrumentID: instrument, AccountID: broker.ID}}
	unpriced := wealthItem(broker, "USD", "", "")
	unpriced.InstrumentID, unpriced.HoldingID = &instrument, &holding
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(bank, "SGD", "100", ""), unpriced, wealthItem(closed, "CNY", "10", "10")),
		wealthClose("2026-08-02", wealthItem(bank, "SGD", "115", ""), unpriced, wealthItem(closed, "CNY", "10", "10")),
	}
	state := reviewChangeState(t, h, reviewAccountState(t, bank, "100"))
	at := time.Date(2026, 8, 2, 10, 0, 0, 0, time.UTC)
	input.Activities = []domain.Activity{
		reviewApplyChange(t, &state, domain.MoneyAddedInput{HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "20", "SGD"), Reason: domain.ReasonIncome, EffectiveAt: at}),
		reviewApplyChange(t, &state, domain.MoneyRemovedInput{HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "5", "SGD"), Reason: domain.ReasonExpense, EffectiveAt: at.Add(time.Hour)}),
	}
	capture := func() []WealthReportNativeAnalysis {
		t.Helper()
		balances := wealthBalances(t, input, "2026-08-02")
		q := analysisBaseQuery(domain.ValuationBase)
		scope := reportAccountHistory(nil).analysisScope(input, WealthReportPeriod{From: q.From, To: q.To}, time.UTC)
		rows, err := buildWealthReportNative(t.Context(), input, q, balances, scope)
		if err != nil || len(rows) != 3 {
			t.Fatal(rows, err)
		}
		return rows
	}
	rows := capture()
	for _, row := range []WealthReportNativeAnalysis{rows[0], rows[2]} {
		a := row.Analysis
		if a.Status != domain.CompletenessUnavailable || a.Income != nil || a.InvestmentReturn != nil ||
			a.AttributionGap != nil || a.SavingsRate != nil || a.ReturnRate != nil {
			t.Fatalf("archived or unpriced exposure reported as known for %s: %+v", row.Currency, a)
		}
	}
	requireNativeWealthDrivers(t, rows[1], "SGD", "15", map[string]string{"income": "20", "spending": "-5"})
	if rate := rows[1].Analysis.SavingsRate; rate == nil || *rate != "0.75" {
		t.Fatal("missing native savings rate")
	}
	// A difference below the component residual tolerance still belongs in
	// the public reconciliation and suppresses a verified savings rate.
	input.Snapshots[1].Items[0].NativeAmount = "115.0001"
	gap := capture()[1].Analysis
	if gap.AttributionGap == nil || gap.AttributionGap.Currency != "SGD" || gap.AttributionGap.Amount != "0.0001" ||
		gap.SavingsRate != nil || gap.Savings == nil || gap.Savings.Amount != "15" {
		t.Fatalf("the native reconciliation hid an unexplained amount %+v", gap)
	}
}

func TestWealthReportNativeNoExposureOrCancelled(t *testing.T) {
	out, err := buildWealthReportNative(t.Context(), AnalysisInputs{}, analysisBaseQuery(domain.ValuationBase), WealthReportBalances{}, reportAnalysisScope{})
	if err != nil || out == nil || len(out) != 0 {
		t.Fatal(out, err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := buildWealthReportNative(ctx, AnalysisInputs{}, analysisBaseQuery(domain.ValuationBase), WealthReportBalances{}, reportAnalysisScope{}); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}
