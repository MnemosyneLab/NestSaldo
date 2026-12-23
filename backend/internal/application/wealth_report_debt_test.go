package application

import (
	"errors"
	"reflect"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func captureDebtReport(t *testing.T, s *Service, from, to string) []WealthReportDebt {
	t.Helper()
	p := WealthReportPeriod{From: from, To: to}
	input, err := s.analysisService().loadInputs(t.Context(), p.query())
	if err != nil {
		t.Fatal(err)
	}
	b, err := buildWealthReportBalances(t.Context(), input, p.query())
	if err != nil {
		t.Fatal(err)
	}
	history, err := s.reportAccountHistory(t.Context(), input)
	if err != nil {
		t.Fatal(err)
	}
	out, err := buildWealthReportDebt(t.Context(), input, p, b, history)
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func TestWealthReportDebtCardPrincipalAndOverpayment(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000").Account
	card := overviewAccount(t, s, owner, "Card", "credit_card", "liability", "balance", "CNY", "80").Account
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 1, 16, 0, 0, 0, time.UTC)
	money := func(text string) domain.Money { return mustMoney(t, text, "CNY") }
	post := func(cmd any) domain.ActivityID {
		t.Helper()
		p, err := s.RecordChange(ctx, cmd)
		if err != nil {
			t.Fatal(err)
		}
		*now = now.Add(time.Minute)
		return p.Activity.ID
	}
	h := bank.HouseholdID
	fee := money("2")
	pay := post(domain.DebtPaymentInput{HouseholdID: h, DebtAccountID: card.ID, CashAccountID: bank.ID, Principal: money("100"), InterestOrFee: &fee, EffectiveAt: *now})
	fee = money("1")
	post(domain.DebtDrawInput{HouseholdID: h, DebtAccountID: card.ID, CashAccountID: bank.ID, Principal: money("15"), OverpaymentReturn: true, Fee: &fee, EffectiveAt: *now})
	*now = now.AddDate(0, 0, 1)
	draw := post(domain.DebtDrawInput{HouseholdID: h, DebtAccountID: card.ID, CashAccountID: bank.ID, Principal: money("35"), EffectiveAt: *now})
	for _, v := range []struct {
		amount string
		reason domain.ActivityReason
	}{{"7", domain.ReasonInterest}, {"3", domain.ReasonFee}, {"25", domain.ReasonCardPurchase}} {
		post(domain.MoneyAddedInput{HouseholdID: h, AccountID: card.ID, Amount: money(v.amount), Reason: v.reason, EffectiveAt: *now})
	}
	post(domain.MoneyRemovedInput{HouseholdID: h, AccountID: card.ID, Amount: money("5"), Reason: domain.ReasonCardRefund, EffectiveAt: *now})
	post(domain.MoneyRemovedInput{HouseholdID: h, AccountID: bank.ID, Amount: money("9"), Reason: domain.ReasonFee, EffectiveAt: *now})
	*now = now.AddDate(0, 0, 1)
	rows := captureDebtReport(t, s, "2026-08-02", "2026-08-03")
	if len(rows) != 2 || !rows[0].Household || rows[1].Household || !reflect.DeepEqual(rows[0].Accounts, rows[1].Accounts) || len(rows[0].Accounts) != 1 {
		t.Fatal(rows)
	}
	row := rows[0].Accounts[0]
	if row.AccountID != card.ID.String() || row.AccountType != "credit_card" || row.Opening.Amount != "80" || row.Closing.Amount != "60" || row.Change.Amount != "-20" || row.WealthReportDebtFlows != rows[0].WealthReportDebtFlows {
		t.Fatal(row)
	}
	requireWealthAmount(t, row.PrincipalPaid, "CNY", "80", "ok", false)
	requireWealthAmount(t, row.Borrowed, "CNY", "30", "ok", false)
	requireWealthAmount(t, row.InterestAndFees, "CNY", "13", "ok", false)
	var facts []string
	for _, e := range row.Events {
		facts = append(facts, e.Kind+" "+e.Amount.Amount)
	}
	if !reflect.DeepEqual(facts, []string{"payment 80", "overpaymentDeposit 20", "interestOrFee 2", "overpaymentReturn 15", "fee 1", "borrow 30", "overpaymentReturn 5", "interest 7", "fee 3"}) ||
		row.Events[0].ActivityID != pay.String() || row.Events[0].Date != "2026-08-02" || row.Events[5].ActivityID != draw.String() {
		t.Fatal(facts)
	}
	first := captureDebtReport(t, s, "2026-08-02", "2026-08-02")[0].Accounts[0]
	second := captureDebtReport(t, s, "2026-08-03", "2026-08-03")[0].Accounts[0]
	if first.Closing.Amount != "0" || first.ClosingOverpayment.Amount != "5" || second.OpeningOverpayment != first.ClosingOverpayment || second.Opening != first.Closing {
		t.Fatal(first, second)
	}
	if _, err := s.UndoChange(ctx, draw); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	full := captureDebtReport(t, s, "2026-08-02", "2026-08-04")[0].Accounts[0]
	if full.Borrowed.Amount != "0" || !full.Events[9].Reversal || full.Events[9].Amount.Amount != "-30" || full.Events[10].Amount.Amount != "-5" {
		t.Fatal(full)
	}
	// The archived draw is linked but the card balance at that draw falls
	// outside this read. Its full cash amount is not proven principal.
	undo := captureDebtReport(t, s, "2026-08-04", "2026-08-04")[0].Accounts[0]
	requireWealthAmount(t, undo.Borrowed, "CNY", "", "unavailable", false)
	if len(undo.Events) != 1 || !undo.Events[0].Reversal || undo.Events[0].NativeAmount != nil {
		t.Fatal(undo)
	}
}

func TestWealthReportDebtLoanEventFXAndUndo(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	cny := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "CNY", "1000").Account
	sgd := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "SGD", "1000").Account
	loan := overviewAccount(t, s, owner, "A loan", "loan", "liability", "balance", "CNY", "100").Account
	foreign := overviewAccount(t, s, owner, "B loan", "loan", "liability", "balance", "SGD", "200").Account
	if _, err := s.fixtureSetFXPreference(ctx, "SGD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	payment := func(debt, cash domain.Account, amount, charge string) domain.ActivityID {
		t.Helper()
		code := debt.DefaultCurrency.String()
		fee := mustMoney(t, charge, code)
		p, err := s.RecordChange(ctx, domain.DebtPaymentInput{HouseholdID: debt.HouseholdID, DebtAccountID: debt.ID, CashAccountID: cash.ID,
			Principal: mustMoney(t, amount, code), InterestOrFee: &fee, EffectiveAt: *now})
		if err != nil {
			t.Fatal(err)
		}
		*now = now.Add(time.Minute)
		return p.Activity.ID
	}
	payment(loan, cny, "50", "3")
	paid := payment(foreign, sgd, "100", "2")
	if _, err := s.RecordChange(ctx, domain.ValueUpdateInput{HouseholdID: loan.HouseholdID, AccountID: loan.ID, NewValue: mustMoney(t, "500", "CNY"), Reason: domain.ReasonReconciliation, EffectiveAt: *now}); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	first := captureDebtReport(t, s, "2026-08-02", "2026-08-02")
	if len(first) != 3 || first[1].Currency != "CNY" || first[2].Currency != "SGD" || len(first[0].Accounts) != 2 {
		t.Fatal(first)
	}
	requireWealthAmount(t, first[0].PrincipalPaid, "CNY", "50", "partial", false)
	requireWealthAmount(t, first[0].InterestAndFees, "CNY", "3", "partial", false)
	requireWealthAmount(t, first[0].Borrowed, "CNY", "0", "ok", false)
	requireWealthAmount(t, first[0].Accounts[0].Change, "CNY", "400", "ok", false)
	missing := first[0].Accounts[1]
	for _, amount := range []WealthReportAmount{missing.Opening, missing.Closing, missing.Change, missing.PrincipalPaid, missing.InterestAndFees, missing.Events[0].Amount} {
		requireWealthAmount(t, amount, "CNY", "", "unavailable", false)
	}
	if missing.Events[0].NativeAmount == nil || missing.Events[0].NativeAmount.Amount != "100" || missing.Events[0].NativeAmount.Currency != "SGD" {
		t.Fatal(missing)
	}
	requireWealthAmount(t, first[2].PrincipalPaid, "SGD", "100", "ok", false)
	requireWealthAmount(t, first[2].InterestAndFees, "SGD", "2", "ok", false)
	for _, q := range [][2]string{{"2026-08-01T12:00:00Z", "5"}, {"2026-08-02T13:00:00Z", "6"}} {
		if _, err := s.AppendManualFXQuote(ctx, "SGD", "CNY", q[1], q[0]); err != nil {
			t.Fatal(err)
		}
	}
	withFX := captureDebtReport(t, s, "2026-08-02", "2026-08-02")
	if !reflect.DeepEqual(first[1:], withFX[1:]) {
		t.Fatal("adding FX changed the native debt ledger")
	}
	requireWealthAmount(t, withFX[0].PrincipalPaid, "CNY", "550", "ok", false)
	requireWealthAmount(t, withFX[0].InterestAndFees, "CNY", "13", "ok", false)
	requireWealthAmount(t, withFX[0].Accounts[1].Closing, "CNY", "600", "ok", false)
	if _, err := s.UndoChange(ctx, paid); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	undo := captureDebtReport(t, s, "2026-08-03", "2026-08-03")
	requireWealthAmount(t, undo[0].PrincipalPaid, "CNY", "-600", "ok", false)
	requireWealthAmount(t, undo[0].InterestAndFees, "CNY", "-12", "ok", false)
	requireWealthAmount(t, undo[2].PrincipalPaid, "SGD", "-100", "ok", false)
	if events := undo[2].Accounts[0].Events; len(events) != 2 || !events[0].Reversal || !events[1].Reversal || events[0].ActivityID == paid.String() {
		t.Fatal(events)
	}
}

func TestWealthReportDebtMissingInventoryIsNotExclusion(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "CNY", "1000").Account
	loan := overviewAccount(t, s, owner, "Loan", "loan", "liability", "balance", "CNY", "100").Account
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	payment, err := s.RecordChange(ctx, domain.DebtPaymentInput{HouseholdID: loan.HouseholdID, DebtAccountID: loan.ID, CashAccountID: bank.ID, Principal: mustMoney(t, "20", "CNY"), EffectiveAt: *now})
	if err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	p := WealthReportPeriod{From: "2026-08-02", To: "2026-08-02"}
	input, err := s.analysisService().loadInputs(ctx, p.query())
	if err != nil {
		t.Fatal(err)
	}
	var opening domain.DailyValuationSnapshot
	for _, day := range input.Snapshots {
		if day.LocalDate == "2026-08-01" {
			opening = day
		}
	}
	read := func(days ...domain.DailyValuationSnapshot) WealthReportDebtAccount {
		t.Helper()
		input.Snapshots = days
		b := wealthBalances(t, input, p.To)
		reports, err := buildWealthReportDebt(ctx, input, p, b, nil)
		if err != nil || len(reports) != 2 || len(reports[0].Accounts) != 1 {
			t.Fatal(reports, err)
		}
		return reports[0].Accounts[0]
	}
	missing := read(opening)
	for _, amount := range []WealthReportAmount{missing.Closing, missing.Change, missing.PrincipalPaid} {
		requireWealthAmount(t, amount, "CNY", "", "unavailable", false)
	}
	if len(missing.Events) != 1 || missing.Events[0].ActivityID != payment.Activity.ID.String() ||
		missing.Events[0].NativeAmount == nil || missing.Events[0].NativeAmount.Amount != "20" {
		t.Fatal("missing day lost evidence of a recorded payment", missing)
	}
	excluded := read(opening, wealthClose(p.To, wealthItem(bank, "CNY", "980", "980")))
	requireWealthAmount(t, excluded.Closing, "CNY", "0", "ok", false)
	requireWealthAmount(t, excluded.PrincipalPaid, "CNY", "0", "ok", false)
	if len(excluded.Events) != 0 {
		t.Fatal("an excluded account generated a payment", excluded)
	}
}

func TestWealthReportDebtReversalBeforeOriginalOrder(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000").Account
	loan := overviewAccount(t, s, owner, "Loan", "loan", "liability", "balance", "CNY", "200").Account
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 2, 10, 0, 0, 0, time.UTC)
	pay, err := s.RecordChange(ctx, domain.DebtPaymentInput{
		HouseholdID: loan.HouseholdID, DebtAccountID: loan.ID, CashAccountID: bank.ID,
		Principal: mustMoney(t, "50", "CNY"), EffectiveAt: *now,
	})
	if err != nil {
		t.Fatal(err)
	}
	*now = now.Add(time.Hour)
	if _, err := s.UndoChange(ctx, pay.Activity.ID); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	p := WealthReportPeriod{From: "2026-08-02", To: "2026-08-02"}
	input, err := s.analysisService().loadInputs(ctx, p.query())
	if err != nil {
		t.Fatal(err)
	}
	b, err := buildWealthReportBalances(ctx, input, p.query())
	if err != nil {
		t.Fatal(err)
	}
	history, err := s.reportAccountHistory(ctx, input)
	if err != nil {
		t.Fatal(err)
	}
	want, err := buildWealthReportDebt(ctx, input, p, b, history)
	if err != nil {
		t.Fatal(err)
	}
	// Place reversal before its original activity to prove two-pass lookup.
	reversed := input
	reversed.Activities = append([]domain.Activity(nil), input.Activities...)
	slices.Reverse(reversed.Activities)
	got, err := buildWealthReportDebt(ctx, reversed, p, b, history)
	if err != nil {
		t.Fatalf("reversal before original failed: %v", err)
	}
	if len(got) != len(want) || got[0].PrincipalPaid != want[0].PrincipalPaid {
		t.Fatalf("mismatch: got %+v, want %+v", got, want)
	}
}

func TestWealthReportDebtFXOverflow(t *testing.T) {
	t.Parallel()
	h := domain.NewHouseholdID()
	cash := analysisAccount(h, "USD", domain.TrackingBalance, domain.RoleAsset)
	loan := analysisAccount(h, "USD", domain.TrackingBalance, domain.RoleLiability)
	input := wealthBalanceFixture(t, cash, loan)
	state := reviewChangeState(t, h, reviewAccountState(t, cash, "999999999999"), reviewAccountState(t, loan, "999999999999"))
	huge := mustMoney(t, "999999999999", "USD")
	input.Activities = []domain.Activity{
		reviewApplyChange(t, &state, domain.DebtPaymentInput{
			HouseholdID: h, DebtAccountID: loan.ID, CashAccountID: cash.ID, Principal: huge, EffectiveAt: state.Now,
		}),
	}
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(cash, "USD", "999999999999", "999999999999"), wealthItem(loan, "USD", "999999999999", "999999999999")),
		wealthClose("2026-08-02", wealthItem(cash, "USD", "0", "0"), wealthItem(loan, "USD", "0", "0")),
	}
	input.FXQuotes = []domain.FXQuote{analysisFXQuote(t, h, "USD", "CNY", "100", state.Now.Add(-time.Hour))}
	p := WealthReportPeriod{From: "2026-08-02", To: "2026-08-02"}
	b := wealthBalances(t, input, p.To)
	_, err := buildWealthReportDebt(t.Context(), input, p, b, nil)
	var problem *domain.Error
	if !errors.As(err, &problem) || problem.Code != domain.ErrDecimalOverflow {
		t.Fatalf("want ErrDecimalOverflow, got %v", err)
	}
}
