package application

import (
	"reflect"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func reportCashFixture(t *testing.T, input AnalysisInputs, query domain.AnalysisQuery, currency, change string) (domain.PeriodAnalysisResult, WealthReportAnalysis) {
	t.Helper()
	assets, err := computeAnalysisForValuationUniverseContext(t.Context(), input, query, false)
	if err != nil {
		t.Fatal(err)
	}
	var a WealthReportAnalysis
	waterfall := projectWealthReportAnalysis(&a, assets, assets, domain.CurrencyCode(currency))
	if err := a.reconcile(waterfall, WealthReportAmount{Amount: change, Currency: currency, Status: "ok"}); err != nil {
		t.Fatal(err)
	}
	if a.AttributionGap == nil || a.AttributionGap.Amount != "0" {
		t.Fatalf("invalid synthetic cash fixture: %+v", a)
	}
	return assets, a
}

func TestWealthReportActivityAccountsAndEvents(t *testing.T) {
	h := domain.NewHouseholdID()
	bank := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	other := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	// Deliberately use the same display name. The account IDs must stay distinct.
	state := reviewChangeState(t, h, reviewAccountState(t, bank, "1000"), reviewAccountState(t, other, "300"))
	input := wealthBalanceFixture(t, bank, other)
	record := func(command any) string {
		t.Helper()
		a := reviewApplyChange(t, &state, command)
		input.Activities = append(input.Activities, a)
		return a.ID.String()
	}
	income := record(domain.MoneyAddedInput{HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "200", "CNY"), Reason: domain.ReasonIncome, EffectiveAt: state.Now})
	gift := record(domain.MoneyAddedInput{HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "25", "CNY"), Reason: domain.ReasonGift, EffectiveAt: state.Now})
	spent := record(domain.MoneyRemovedInput{HouseholdID: h, AccountID: other.ID, Amount: mustMoney(t, "90", "CNY"), Reason: domain.ReasonExpense, EffectiveAt: state.Now})
	record(domain.MoneyRemovedInput{HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "10", "CNY"), Reason: domain.ReasonExpense, EffectiveAt: state.Now})
	amount, fee := mustMoney(t, "500", "CNY"), mustMoney(t, "7", "CNY")
	record(domain.CashTransferInput{HouseholdID: h, FromAccountID: bank.ID, ToAccountID: other.ID, Sent: amount, Received: amount, Fee: &fee, EffectiveAt: state.Now})
	record(domain.MoneyAddedInput{HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "130", "CNY"), Reason: domain.ReasonInterest, EffectiveAt: state.Now})
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(bank, "CNY", "1000", "1000"), wealthItem(other, "CNY", "300", "300")),
		wealthClose("2026-08-02", wealthItem(bank, "CNY", "838", "838"), wealthItem(other, "CNY", "710", "710")),
	}
	assets, analysis := reportCashFixture(t, input, analysisBaseQuery(domain.ValuationBase), "CNY", "248")
	rows, err := buildWealthReportActivity(assets, input, analysis)
	if err != nil || rows == nil || len(rows.Accounts) != 2 || len(rows.Top) != 3 {
		t.Fatal(rows, err)
	}
	first, second := rows.Accounts[0], rows.Accounts[1]
	if first.AccountID != bank.ID.String() || first.Name != bank.Name || first.Income.Amount != "225" || first.Expenses.Amount != "10" ||
		second.AccountID != other.ID.String() || second.Income.Amount != "0" || second.Expenses.Amount != "90" {
		t.Fatal(rows.Accounts)
	}
	for i, want := range []struct{ id, kind, amount string }{{income, "income", "200"}, {spent, "spending", "-90"}, {gift, "income", "25"}} {
		got := rows.Top[i]
		if got.ActivityID != want.id || got.Kind != want.kind || got.Money.Amount != want.amount || got.Money.Currency != "CNY" || got.Date != "2026-08-02" {
			t.Fatal(got, want)
		}
	}
	slices.Reverse(input.Activities)
	slices.Reverse(assets.Days)
	again, err := buildWealthReportActivity(assets, input, analysis)
	if err != nil || !reflect.DeepEqual(again, rows) {
		t.Fatal("input ordering changed the saved breakdown", again, err)
	}
	if analysis.SavingsRate == nil {
		t.Fatal("fully recorded income and spending should support a savings rate")
	}
	assets.Days[0].ValuationAwaitingConfirmation = true
	if recordedCashFlowsComparable(assets.Days, nil) {
		t.Fatal("unconfirmed valuation supported a savings rate")
	}
	assets.Days[0].ValuationAwaitingConfirmation = false
	assets.Days[0].ValuationMissing = true
	if recordedCashFlowsComparable(assets.Days, nil) {
		t.Fatal("missing valuation supported a savings rate")
	}
}

func TestWealthReportActivityExactFXAndNative(t *testing.T) {
	h := domain.NewHouseholdID()
	bank := analysisAccount(h, "USD", domain.TrackingBalance, domain.RoleAsset)
	state := reviewChangeState(t, h, reviewAccountState(t, bank, "100"))
	input := wealthBalanceFixture(t, bank)
	for range 2 {
		input.Activities = append(input.Activities, reviewApplyChange(t, &state, domain.MoneyAddedInput{
			HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "0.0001", "USD"), Reason: domain.ReasonIncome, EffectiveAt: state.Now,
		}))
	}
	fx := reviewFXQuote(t, h, "USD", "6.6", state.Now.AddDate(0, 0, -1))
	fx.SourceKind = domain.QuoteSourceManual
	input.FXQuotes = []domain.FXQuote{fx}
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", reviewExactItem(t, bank.ID, "USD", "100", "660", nil, nil, "", fx.ID.String())),
		wealthClose("2026-08-02", reviewExactItem(t, bank.ID, "USD", "100.0002", "660.00132", nil, nil, "", fx.ID.String())),
	}
	assets, analysis := reportCashFixture(t, input, analysisBaseQuery(domain.ValuationBase), "CNY", "0.0013")
	rows, err := buildWealthReportActivity(assets, input, analysis)
	// Each event rounds to 0.0007, but the two events together round to 0.0013.
	if err != nil || rows == nil || len(rows.Top) != 2 || rows.Top[0].ActivityID >= rows.Top[1].ActivityID ||
		rows.Top[0].Money.Amount != "0.0007" || rows.Accounts[0].Income.Amount != "0.0013" || rows.Accounts[0].Income.Currency != "CNY" {
		t.Fatal(rows, err)
	}
	input.FXQuotes = nil
	if got, err := buildWealthReportActivity(assets, input, analysis); err != nil || got != nil {
		t.Fatal("published unverifiable base contributions", got, err)
	}
	query := analysisBaseQuery(domain.ValuationNative)
	query.Scope = domain.AnalysisScope{Kind: domain.ScopeCurrency, ID: "USD"}
	assets, analysis = reportCashFixture(t, input, query, "USD", "0.0002")
	rows, err = buildWealthReportActivity(assets, input, analysis)
	if err != nil || rows == nil || rows.Accounts[0].Income.Amount != "0.0002" || rows.Top[0].Money.Amount != "0.0001" || rows.Top[0].Money.Currency != "USD" {
		t.Fatal(rows, err)
	}
}

func TestWealthReportActivityUnreconciledAccountRounding(t *testing.T) {
	h := domain.NewHouseholdID()
	first := analysisAccount(h, "USD", domain.TrackingBalance, domain.RoleAsset)
	second := analysisAccount(h, "USD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, first, second)
	state := reviewChangeState(t, h, reviewAccountState(t, first, "100"), reviewAccountState(t, second, "100"))
	fx := reviewFXQuote(t, h, "USD", "6.6", state.Now.AddDate(0, 0, -1))
	fx.SourceKind = domain.QuoteSourceManual
	input.FXQuotes = []domain.FXQuote{fx}
	var previous, current []domain.DailyValuationSnapshotItem
	for _, bank := range []domain.Account{first, second} {
		input.Activities = append(input.Activities, reviewApplyChange(t, &state, domain.MoneyAddedInput{
			HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "0.0001", "USD"), Reason: domain.ReasonIncome, EffectiveAt: state.Now,
		}))
		previous = append(previous, reviewExactItem(t, bank.ID, "USD", "100", "660", nil, nil, "", fx.ID.String()))
		current = append(current, reviewExactItem(t, bank.ID, "USD", "100.0001", "660.00066", nil, nil, "", fx.ID.String()))
	}
	input.Snapshots = []domain.DailyValuationSnapshot{wealthClose("2026-08-01", previous...), wealthClose("2026-08-02", current...)}
	assets, analysis := reportCashFixture(t, input, analysisBaseQuery(domain.ValuationBase), "CNY", "0.0013")
	// Two independently rounded account totals would sum to 0.0014.
	if got, err := buildWealthReportActivity(assets, input, analysis); err != nil || got != nil {
		t.Fatal("published account totals disagree with the household", got, err)
	}
}

func TestWealthReportActivityRefundAndEvidence(t *testing.T) {
	h := domain.NewHouseholdID()
	bank := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	state := reviewChangeState(t, h, reviewAccountState(t, bank, "200"))
	original := reviewApplyChange(t, &state, domain.MoneyRemovedInput{
		HouseholdID: h, AccountID: bank.ID, Amount: mustMoney(t, "90", "CNY"), Reason: domain.ReasonExpense, EffectiveAt: state.Now.Add(-24 * time.Hour),
	})
	undo, err := domain.InverseChangeAt(state, original, original.Effects, state.Now.Add(-19*time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	input := wealthBalanceFixture(t, bank)
	input.Origin.Timezone = "Asia/Singapore"
	input.Activities = []domain.Activity{original, undo.Activity}
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(bank, "CNY", "110", "110")),
		wealthClose("2026-08-02", wealthItem(bank, "CNY", "200", "200")),
	}
	for i := range input.Snapshots {
		input.Snapshots[i].CutoffAt = input.Snapshots[i].CutoffAt.Add(-8 * time.Hour)
	}
	assets, summary := reportCashFixture(t, input, analysisBaseQuery(domain.ValuationBase), "CNY", "90")
	rows, err := buildWealthReportActivity(assets, input, summary)
	if err != nil || rows == nil || len(rows.Top) != 1 || rows.Top[0].ActivityID != undo.Activity.ID.String() ||
		rows.Top[0].Date != "2026-08-02" || rows.Top[0].Money.Amount != "90" || rows.Top[0].Kind != "spending" || rows.Accounts[0].Expenses.Amount != "-90" {
		t.Fatal(rows, err)
	}
	omit := func(a WealthReportAnalysis) {
		t.Helper()
		if got, err := buildWealthReportActivity(assets, input, a); got != nil || err != nil {
			t.Fatal("published unsupported detail", got, err)
		}
	}
	mismatch := summary
	mismatch.Expenses = &domain.MoneyView{Currency: "CNY", Amount: "90"}
	omit(mismatch)
	mismatch = summary
	mismatch.AttributionGap = nil
	omit(mismatch)
	mismatch = summary
	mismatch.Status = domain.CompletenessPartial
	omit(mismatch)
	assets.Days[0].ValuationAwaitingConfirmation = true
	omit(summary)
	assets.Days[0].ValuationAwaitingConfirmation = false
	effects := assets.Days[0].AttributedEffects
	assets.Days[0].AttributedEffects = append(slices.Clone(effects), effects...)
	omit(summary)
	assets.Days[0].AttributedEffects = nil
	omit(summary)
	assets.Days[0].AttributedEffects = effects
	input.Activities = input.Activities[:1]
	omit(summary)
}
