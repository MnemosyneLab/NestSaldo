package application

import (
	"context"
	"errors"
	"reflect"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

func reportEventFixture(t *testing.T, input AnalysisInputs, period WealthReportPeriod, balances WealthReportBalances) *WealthReportEvents {
	t.Helper()
	got, err := buildWealthReportEvents(t.Context(), input, period, balances, nil)
	if err != nil {
		t.Fatal(err)
	}
	if got != nil {
		if got.Household == nil || got.Unpriced == nil || got.Currencies == nil || got.Milestones == nil {
			t.Fatal("missing array in the event payload", got)
		}
		data, err := jsoncodec.Marshal(got)
		if err != nil {
			t.Fatal(err)
		}
		var reopened WealthReportEvents
		if err := jsoncodec.Unmarshal(data, &reopened); err != nil || !reflect.DeepEqual(got, &reopened) {
			t.Fatal("event evidence changed during serialization", err)
		}
	}
	return got
}

func TestWealthReportEventsCapturedFXAndTransfers(t *testing.T) {
	ctx := t.Context()
	s, _, owner, clock := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "CNY", "900")
	broker, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Broker", AccountType: "brokerage", BalanceSheetRole: "asset",
		TrackingMode: "holdings", DefaultCurrency: "CNY", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{owner}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureAppendAccountCashValue(ctx, broker.Account.ID, "500", "USD", "2026-08-01"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureSetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	*clock = time.Date(2026, 8, 2, 5, 0, 0, 0, time.UTC)
	fee, amount := mustMoney(t, "12", "CNY"), mustMoney(t, "601", "CNY")
	transfer, err := s.RecordChange(ctx, domain.CashTransferInput{HouseholdID: origin.HouseholdID,
		FromAccountID: bank.Account.ID, ToAccountID: broker.Account.ID, Sent: amount, Received: amount, Fee: &fee, EffectiveAt: *clock})
	if err != nil {
		t.Fatal(err)
	}
	*clock = clock.Add(time.Hour)
	conversion, err := s.RecordChange(ctx, domain.FXConversionInput{HouseholdID: origin.HouseholdID, AccountID: broker.Account.ID,
		Sold: mustMoney(t, "100.0001", "USD"), Bought: mustMoney(t, "590", "CNY"), EffectiveAt: *clock})
	if err != nil {
		t.Fatal(err)
	}
	*clock = clock.AddDate(0, 0, 1)
	p := WealthReportPeriod{Kind: "week", From: "2026-08-02", To: "2026-08-02", Preview: true}
	read := func() *WealthReportEvents {
		t.Helper()
		input, err := s.analysisService().loadInputs(ctx, p.query())
		if err != nil {
			t.Fatal(err)
		}
		return reportEventFixture(t, input, p, wealthBalances(t, input, p.To))
	}
	// A close after the activity must not price the outgoing principal.
	if _, err := s.AppendManualFXQuote(ctx, "USD", "CNY", "9", "2026-08-02T07:00:00Z"); err != nil {
		t.Fatal(err)
	}
	got := read()
	if got == nil || len(got.Household) != 1 || len(got.Unpriced) != 1 || len(got.Currencies) != 2 {
		t.Fatal(got)
	}
	sent, sold := got.Household[0], got.Unpriced[0]
	if sent.ActivityID != transfer.Activity.ID.String() || sent.AccountID != bank.Account.ID.String() || sent.OtherAccountID != broker.Account.ID.String() ||
		sent.Name != "Cash" || sent.OtherName != "Broker" || sent.Money.Amount != "601" || *sent.Base != sent.Money || *sent.OtherMoney != sent.Money {
		t.Fatal("transfer fee or second leg counted as principal", sent)
	}
	if sold.ActivityID != conversion.Activity.ID.String() || sold.Money.Currency != "USD" || sold.Money.Amount != "100.0001" ||
		sold.OtherMoney.Currency != "CNY" || sold.OtherMoney.Amount != "590" || sold.Base != nil || sold.FXID != "" {
		t.Fatal("unpriced exchange lost its two legs", sold)
	}
	cny, usd := got.Currencies[0], got.Currencies[1]
	if cny.Currency != "CNY" || len(cny.Top) != 2 || cny.Top[0].ActivityID != sent.ActivityID || cny.Top[1].ActivityID != sold.ActivityID ||
		usd.Currency != "USD" || len(usd.Top) != 1 || usd.Top[0].ActivityID != sold.ActivityID {
		t.Fatal(got.Currencies)
	}
	if _, err := s.AppendManualFXQuote(ctx, "USD", "CNY", "6.1", "2026-08-02T06:00:00Z"); err != nil {
		t.Fatal(err)
	}
	priced := read()
	if len(priced.Unpriced) != 0 || len(priced.Household) != 2 || priced.Household[0].ActivityID != sold.ActivityID ||
		priced.Household[0].Base.Amount != "610.0006" || priced.Household[0].Base.Currency != "CNY" || priced.Household[0].FXID == "" ||
		priced.Currencies[0].Top[0].ActivityID != sent.ActivityID {
		t.Fatal("household and original currency rankings must be independent", priced)
	}
	if _, err := s.UndoChange(ctx, conversion.Activity.ID); err != nil {
		t.Fatal(err)
	}
	*clock = clock.AddDate(0, 0, 1)
	if !reflect.DeepEqual(priced, read()) {
		t.Fatal("later undo changed an earlier report")
	}
	p.To = "2026-08-03"
	if updated := read(); len(updated.Household) != 1 || updated.Household[0].ActivityID != sent.ActivityID || len(updated.Currencies) != 1 {
		t.Fatal("undone exchange remained in the ranking", updated)
	}
}

func TestWealthReportEventsTradePrincipalAndDividend(t *testing.T) {
	h := domain.NewHouseholdID()
	account := analysisAccount(h, "USD", domain.TrackingHoldings, domain.RoleAsset)
	input := wealthBalanceFixture(t, account)
	state := reviewChangeState(t, h, reviewAccountState(t, account, "0"))
	instrumentID, holdingID := domain.NewInstrumentID(), domain.NewHoldingID()
	state.Cash[account.ID] = map[domain.CurrencyCode]domain.Money{"USD": mustMoney(t, "100", "USD")}
	state.Holdings[holdingID] = domain.ChangeHoldingState{ID: holdingID, AccountID: account.ID, InstrumentID: instrumentID, Currency: "USD", Current: mustQuantity(t, "0")}
	state.Instruments[instrumentID] = domain.Instrument{ID: instrumentID, HouseholdID: h, Type: domain.InstrumentStock, QuoteCurrency: "USD", Name: "Synthetic"}
	fee := mustMoney(t, "3", "USD")
	trade := domain.TradeInput{HouseholdID: h, SettlementAccountID: account.ID, HoldingID: holdingID, InstrumentID: instrumentID,
		Side: domain.TradeBuy, Quantity: mustQuantity(t, "1"), Gross: mustMoney(t, "10", "USD"), Fee: &fee, EffectiveAt: state.Now}
	buy := reviewApplyChange(t, &state, trade)
	dividend := reviewApplyChange(t, &state, domain.CashDividendInput{HouseholdID: h, HoldingID: holdingID, Amount: mustMoney(t, "0.0012", "USD"), EffectiveAt: state.Now})
	trade.Side, trade.Gross = domain.TradeSell, mustMoney(t, "11", "USD")
	sell := reviewApplyChange(t, &state, trade)
	input.Activities = []domain.Activity{buy, dividend, sell}
	input.FXQuotes = []domain.FXQuote{analysisFXQuote(t, h, "CNY", "USD", "8", state.Now)}
	p := WealthReportPeriod{Kind: "month", From: "2026-08-01", To: "2026-08-02"}
	got := reportEventFixture(t, input, p, WealthReportBalances{})
	if got == nil || len(got.Household) != 3 || len(got.Currencies) != 1 || len(got.Currencies[0].Top) != 3 {
		t.Fatal(got)
	}
	for i, want := range []struct{ kind, native, base string }{{"sell", "11", "1.375"}, {"buy", "10", "1.25"}, {"cash_dividend", "0.0012", "0.0002"}} {
		r := got.Household[i]
		if r.Kind != want.kind || r.Money.Amount != want.native || r.Base.Amount != want.base || r.OtherMoney != nil || r.FXID != input.FXQuotes[0].ID.String() {
			t.Fatal(r)
		}
	}
	slices.Reverse(input.Activities)
	slices.Reverse(buy.Effects)
	input.Activities = append(input.Activities, buy)
	if !reflect.DeepEqual(got, reportEventFixture(t, input, p, WealthReportBalances{})) {
		t.Fatal("loading order or a duplicate activity changed the ranking")
	}
	input.Activities = []domain.Activity{sell}
	input.Activities[0].Effects = sell.Effects[1:]
	if rows := reportEventFixture(t, input, p, WealthReportBalances{}); rows != nil {
		t.Fatal("trade with missing quantity evidence", rows)
	}
	input.Activities = []domain.Activity{sell}
	sell.TradeDetail.Gross = mustMoney(t, "12", "USD")
	if rows := reportEventFixture(t, input, p, WealthReportBalances{}); rows != nil {
		t.Fatal("published contradictory trade evidence", rows)
	}
}

func TestWealthReportEventsRankBeforeMoneyRounding(t *testing.T) {
	h := domain.NewHouseholdID()
	src := analysisAccount(h, "SGD", domain.TrackingBalance, domain.RoleAsset)
	dst := analysisAccount(h, "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, src, dst)
	state := reviewChangeState(t, h, reviewAccountState(t, src, "100"), reviewAccountState(t, dst, "0"))
	for i, amount := range []string{"1.0002", "1.0001"} {
		m := mustMoney(t, amount, "SGD")
		at := state.Now.Add(time.Duration(i-1) * time.Minute)
		input.Activities = append(input.Activities, reviewApplyChange(t, &state, domain.CashTransferInput{
			HouseholdID: h, FromAccountID: src.ID, ToAccountID: dst.ID, Sent: m, Received: m, EffectiveAt: at}))
	}
	input.FXQuotes = []domain.FXQuote{analysisFXQuote(t, h, "CNY", "SGD", "8", state.Now.Add(-time.Hour))}
	out := reportEventFixture(t, input, WealthReportPeriod{Kind: "week", From: "2026-08-02", To: "2026-08-02"}, WealthReportBalances{})
	if out == nil || len(out.Household) != 2 || out.Household[0].Base.Amount != "0.125" ||
		out.Household[1].Base.Amount != "0.125" || out.Household[0].Money.Amount != "1.0002" {
		t.Fatal("a rounded tie favored a smaller, more recent event", out)
	}
}

func TestWealthReportEventsUnpricedRankingAndBoundaries(t *testing.T) {
	h := domain.NewHouseholdID()
	src := analysisAccount(h, "SGD", domain.TrackingBalance, domain.RoleAsset)
	dst := analysisAccount(h, "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, src, dst)
	input.Origin.Timezone = "Pacific/Kiritimati"
	state := reviewChangeState(t, h, reviewAccountState(t, src, "1000"), reviewAccountState(t, dst, "0"))
	for i, amount := range []string{"500", "100", "99", "98", "97"} {
		m := mustMoney(t, amount, "SGD")
		at := time.Date(2026, 8, 2, 9, 59+i, 0, 0, time.UTC)
		a := reviewApplyChange(t, &state, domain.CashTransferInput{HouseholdID: h, FromAccountID: src.ID, ToAccountID: dst.ID, Sent: m, Received: m, EffectiveAt: at})
		input.Activities = append(input.Activities, a)
	}
	p := WealthReportPeriod{Kind: "week", From: "2026-08-03", To: "2026-08-03"}
	out := reportEventFixture(t, input, p, WealthReportBalances{})
	if out == nil || len(out.Unpriced) != 3 || len(out.Household) != 0 || len(out.Currencies) != 1 || len(out.Currencies[0].Top) != 3 {
		t.Fatal(out)
	}
	for i := range 3 {
		if out.Unpriced[i].ActivityID != input.Activities[4-i].ID.String() || out.Unpriced[i].Date != p.From ||
			out.Currencies[0].Top[i].ActivityID != input.Activities[i+1].ID.String() {
			t.Fatal("unpriced household rows must use time, native rows must use amount", out)
		}
	}
	input.Activities = input.Activities[1:2]
	input.Portfolio.Accounts[1].Account.IncludeInNetWorth = false
	if got := reportEventFixture(t, input, p, WealthReportBalances{}); got != nil {
		t.Fatal("included an out-of-scope account", got)
	}
	input.Portfolio.Accounts[1].Account.IncludeInNetWorth = true
	input.Activities[0].Effects = input.Activities[0].Effects[:1]
	if got := reportEventFixture(t, input, p, WealthReportBalances{}); got != nil {
		t.Fatal("paired a one-sided transfer", got)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := buildWealthReportEvents(ctx, input, p, WealthReportBalances{}, nil); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}

func TestWealthReportMilestonesAnnualEvidence(t *testing.T) {
	calendar := testReportCalendar(t, "UTC", "2023-01-03T00:00:00Z", "2025-01-01T12:00:00Z")
	p, balances := highlightSeries(t, calendar, "year/2024-01-01/2024-12-31/", "-1", map[string]string{
		"2024-01-01": "0", "2024-01-02": "0.0001", "2024-01-04": "-10", "2024-01-06": "10000",
		"2024-02-28": "99999.9999", "2024-02-29": "100000", "2024-03-01": "0", "2024-12-31": "900000",
	})
	s := &balances.Household
	s.Opening.Liabilities = WealthReportAmount{Currency: "CNY", Amount: "1", Status: "ok"}
	for i := range s.Trend {
		s.Trend[i].Liabilities = WealthReportAmount{Currency: "CNY", Amount: "0", Status: "ok"}
	}
	input := wealthBalanceFixture(t, analysisAccount(domain.NewHouseholdID(), "CNY", domain.TrackingBalance, domain.RoleAsset))
	out := reportEventFixture(t, input, p, balances)
	if out == nil || len(out.Milestones) != 3 || len(out.Household) != 0 {
		t.Fatal(out)
	}
	debt, net, threshold := out.Milestones[0], out.Milestones[1], out.Milestones[2]
	if debt.Kind != "debt_zero" || debt.Before.Date != "2023-12-31" || debt.Before.Money.Amount != "1" || debt.After.Money.Amount != "0" ||
		net.Kind != "net_positive" || net.Before.Money.Amount != "0" || net.After.Money.Amount != "0.0001" ||
		threshold.Kind != "net_threshold" || threshold.Before.Money.Amount != "99999.9999" || threshold.After.Date != "2024-02-29" ||
		threshold.Threshold.Amount != "100000" || threshold.Threshold.Currency != "CNY" {
		t.Fatal(out.Milestones)
	}
	// Backfilling an earlier close moves the threshold date on recalculation.
	s.Trend[10].NetWorth.Amount = "100001"
	if rows := reportEventFixture(t, input, p, balances); rows.Milestones[2].After.Date != "2024-01-11" || threshold.After.Date != "2024-02-29" {
		t.Fatal(rows)
	}
	s.Opening.NetWorth.Amount = "100000"
	if rows := reportEventFixture(t, input, p, balances); len(rows.Milestones) != 2 {
		t.Fatal("credited a threshold already met at the prior close", rows)
	}
	s.Trend[300].NetWorth.Estimated = true
	if rows := reportEventFixture(t, input, p, balances); len(rows.Milestones) != 1 || rows.Milestones[0].Kind != "debt_zero" {
		t.Fatal("estimated net worth should suppress only net worth milestones", rows)
	}
	// CNY zero rounded from a small foreign liability cannot establish payoff.
	balances.Currencies = []WealthReportSeries{{Currency: "JPY", Trend: []WealthReportBalance{
		{Date: "2024-01-01", Liabilities: WealthReportAmount{Currency: "JPY", Amount: "0.0001", Status: "ok"}},
	}}}
	if got := reportEventFixture(t, input, p, balances); got != nil {
		t.Fatal("debt still outstanding", got)
	}
}

func TestWealthReportMilestonesPreviewAndGaps(t *testing.T) {
	calendar := testReportCalendar(t, "UTC", "2024-02-26T12:00:00Z", "2024-03-01T12:00:00Z")
	p, b := highlightSeries(t, calendar, "year/2024-01-01/2024-12-31/", "-1", map[string]string{
		"2024-02-26": "10000", "2024-02-27": "1", "2024-02-28": "10000", "2024-02-29": "1000000.0001",
	})
	input := wealthBalanceFixture(t, analysisAccount(domain.NewHouseholdID(), "CNY", domain.TrackingBalance, domain.RoleAsset))
	out := reportEventFixture(t, input, p, b)
	if out == nil || len(out.Milestones) != 1 || out.Milestones[0].Threshold.Amount != "1000000" || out.Milestones[0].After.Date != p.To {
		t.Fatal("starting point treated as a closed day or preview lost its last close", out)
	}
	b.Household.Trend[1].NetWorth.Status = "partial"
	if rows := reportEventFixture(t, input, p, b); rows != nil {
		t.Fatal("inferred a first crossing over a gap", rows)
	}
	b.Household.Trend[1].NetWorth.Status = "ok"
	p.Kind = "quarter"
	if rows := reportEventFixture(t, input, p, b); rows != nil {
		t.Fatal("annual milestones leaked into a quarter", rows)
	}
}

func TestWealthReportMilestonesSmallForeignDebtPayoff(t *testing.T) {
	calendar := testReportCalendar(t, "UTC", "2023-01-03T00:00:00Z", "2025-01-01T12:00:00Z")
	p, balances := highlightSeries(t, calendar, "year/2024-01-01/2024-12-31/", "50", map[string]string{
		"2024-01-01": "50", "2024-01-02": "50",
	})
	s := &balances.Household
	s.Opening.Liabilities = WealthReportAmount{Currency: "CNY", Amount: "1", Status: string(domain.CompletenessOK)}
	for i := range s.Trend {
		// Day 1 rounds tiny JPY debt to 0 in base currency CNY; Day 2 is truly 0.
		s.Trend[i].Liabilities = WealthReportAmount{Currency: "CNY", Amount: "0", Status: string(domain.CompletenessOK)}
	}
	jpyTrend := make([]WealthReportBalance, len(s.Trend))
	for i, row := range s.Trend {
		amt := "0"
		if i == 0 {
			amt = "0.0001"
		}
		jpyTrend[i] = WealthReportBalance{
			Date:        row.Date,
			Liabilities: WealthReportAmount{Currency: "JPY", Amount: amt, Status: string(domain.CompletenessOK)},
		}
	}
	balances.Currencies = []WealthReportSeries{{
		Currency: "JPY",
		Opening: WealthReportBalance{
			Date:        s.Opening.Date,
			Liabilities: WealthReportAmount{Currency: "JPY", Amount: "100", Status: string(domain.CompletenessOK)},
		},
		Trend: jpyTrend,
	}}
	input := wealthBalanceFixture(t, analysisAccount(domain.NewHouseholdID(), "CNY", domain.TrackingBalance, domain.RoleAsset))
	out := reportEventFixture(t, input, p, balances)
	if out == nil || len(out.Milestones) != 1 {
		t.Fatalf("expected debt_zero milestone on day 2, got %+v", out)
	}
	got := out.Milestones[0]
	if got.Kind != "debt_zero" || got.Before.Date != "2024-01-01" || got.After.Date != "2024-01-02" || got.After.Money.Amount != "0" {
		t.Fatalf("unexpected debt_zero milestone: %+v", got)
	}
	// Incomplete/estimated native liability data must still suppress debt_zero.
	balances.Currencies[0].Trend[0].Liabilities.Estimated = true
	if suppressed := reportEventFixture(t, input, p, balances); suppressed != nil {
		t.Fatalf("estimated native liability should suppress debt_zero, got %+v", suppressed)
	}
}

func TestWealthReportEventsFXOverflow(t *testing.T) {
	h := domain.NewHouseholdID()
	src := analysisAccount(h, "USD", domain.TrackingBalance, domain.RoleAsset)
	dst := analysisAccount(h, "USD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, src, dst)
	state := reviewChangeState(t, h, reviewAccountState(t, src, "999999999999"), reviewAccountState(t, dst, "0"))
	huge := mustMoney(t, "999999999999", "USD")
	input.Activities = []domain.Activity{
		reviewApplyChange(t, &state, domain.CashTransferInput{
			HouseholdID: h, FromAccountID: src.ID, ToAccountID: dst.ID, Sent: huge, Received: huge, EffectiveAt: state.Now,
		}),
	}
	input.FXQuotes = []domain.FXQuote{analysisFXQuote(t, h, "USD", "CNY", "100", state.Now.Add(-time.Hour))}
	_, err := buildWealthReportEvents(t.Context(), input, WealthReportPeriod{Kind: "week", From: "2026-08-02", To: "2026-08-02"}, WealthReportBalances{}, nil)
	var problem *domain.Error
	if !errors.As(err, &problem) || problem.Code != domain.ErrDecimalOverflow {
		t.Fatalf("want ErrDecimalOverflow, got %v", err)
	}
}
