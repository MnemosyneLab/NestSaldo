package application

import (
	"context"
	"errors"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/shopspring/decimal"
)

func TestCreditCardOverpaymentLedgerAndValuation(t *testing.T) {
	ctx, s, repo, db, boot, setNow := historicalInsertionFixture(t)
	household := boot.Household.ID
	create := func(kind, role, amount string) domain.AccountID {
		t.Helper()
		record, err := s.fixtureCreateAccount(ctx, AccountInput{Name: kind, AccountType: kind, BalanceSheetRole: role,
			TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: amount, IncludeInNetWorth: true,
			OwnerIDs: []domain.MemberID{boot.Members[0].ID}})
		if err != nil {
			t.Fatal(err)
		}
		return record.Account.ID
	}
	bank, card, loan := create("bank_account", "asset", "3000"), create("credit_card", "liability", "800"), create("loan", "liability", "0")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	// Write a debt-only snapshot using the same format existing ledgers have.
	setNow(historicalInsertionTime(26))
	legacyBasis, _, err := s.BuildDailyValuationSnapshot(ctx, "2026-09-25")
	if err != nil || legacyBasis.LiabilitiesAmount.CanonicalAmount() != "800" {
		t.Fatalf("opening snapshot: %+v, %v", legacyBasis, err)
	}

	at := historicalInsertionTime(26)
	money := func(raw string) domain.Money { return mustMoney(t, raw, "CNY") }
	pay := func(id domain.AccountID, principal, fee string) domain.DebtPaymentInput {
		charge := money(fee)
		return domain.DebtPaymentInput{HouseholdID: household, DebtAccountID: id, CashAccountID: bank, Principal: money(principal), InterestOrFee: &charge, EffectiveAt: at}
	}
	returnCredit := func(principal, fee string) domain.DebtDrawInput {
		charge := money(fee)
		return domain.DebtDrawInput{HouseholdID: household, DebtAccountID: card, CashAccountID: bank, Principal: money(principal), OverpaymentReturn: true, Fee: &charge, EffectiveAt: at}
	}
	purchase := func(amount string) domain.MoneyAddedInput {
		return domain.MoneyAddedInput{HouseholdID: household, AccountID: card, Amount: money(amount), Reason: domain.ReasonCardPurchase, EffectiveAt: at}
	}
	refund := func(amount string) domain.MoneyRemovedInput {
		return domain.MoneyRemovedInput{HouseholdID: household, AccountID: card, Amount: money(amount), Reason: domain.ReasonCardRefund, EffectiveAt: at}
	}
	check := func(cash, debt, assets, liabilities, net string) {
		t.Helper()
		for id, want := range map[domain.AccountID]string{bank: cash, card: debt} {
			record, err := s.accountRecord(ctx, id)
			if err != nil || record.LatestValue == nil || record.LatestValue.Amount.CanonicalAmount() != want {
				t.Fatalf("balance of %s: %+v, %v; want %s", id, record.LatestValue, err, want)
			}
		}
		overview, err := s.Overview(ctx, domain.AccountFilter{})
		if err != nil || overview.Assets.String() != assets || overview.Liabilities.String() != liabilities || overview.NetWorth.String() != net ||
			overview.DisplayValuation.Assets.Total == nil || overview.DisplayValuation.Assets.Total.Amount != assets {
			t.Fatalf("overview: %s/%s/%s, %+v, %v; want %s/%s/%s", overview.Assets, overview.Liabilities, overview.NetWorth, overview.DisplayValuation, err, assets, liabilities, net)
		}
	}
	post := func(command any, cash, debt, assets, liabilities, net string) domain.ActivityID {
		t.Helper()
		preview, err := s.PreviewChange(ctx, command)
		if err != nil {
			t.Fatal(err)
		}
		// The public preview is signed for display; stored endpoints stay on
		// the debt basis. Compare the latter with the commit and stored event.
		saved, err := s.RecordChange(ctx, command)
		if err != nil || !reflect.DeepEqual(preview.Resulting, saved.Resulting) {
			t.Fatalf("preview %v vs commit %v (%v)", preview.Resulting, saved.Resulting, err)
		}
		read, err := repo.Activity(ctx, household, saved.Activity.ID)
		if err != nil {
			t.Fatal(err)
		}
		for _, result := range preview.Resulting {
			if !slices.ContainsFunc(read.Resulting, func(got domain.EndpointView) bool {
				return *got.AccountID == *result.AccountID && got.Amount == result.Amount && got.Currency == result.Currency
			}) {
				t.Fatalf("missing endpoint %v on readback %v", result, read.Resulting)
			}
		}
		check(cash, debt, assets, liabilities, net)
		at = at.AddDate(0, 0, 1)
		setNow(at)
		return saved.Activity.ID
	}
	reject := func(command any, code domain.ErrorCode) {
		t.Helper()
		before := cashTransferFacts(t, db)
		for _, run := range []func() (domain.ChangePreview, error){
			func() (domain.ChangePreview, error) { return s.PreviewChange(ctx, command) },
			func() (domain.ChangePreview, error) { return s.RecordChange(ctx, command) },
		} {
			var failure *domain.Error
			if _, err := run(); !errors.As(err, &failure) || failure.Code != code {
				t.Fatalf("%T: %v, want %s", command, err, code)
			}
			if after := cashTransferFacts(t, db); !reflect.DeepEqual(after, before) {
				t.Fatalf("rejected command wrote facts: %v → %v", before, after)
			}
		}
	}

	post(pay(card, "100", "0"), "2900", "700", "2900", "700", "2200")
	post(pay(card, "700", "0"), "2200", "0", "2200", "0", "2200")
	post(purchase("800"), "2200", "800", "2200", "800", "1400")
	overpaymentID := post(pay(card, "1000", "0"), "1200", "-200", "1400", "0", "1400")
	detail, err := s.ReadAccountDetail(ctx, card)
	if err != nil || detail.Valuation == nil || detail.Valuation.DisplayValue.Value.Amount != "-200" {
		t.Fatalf("account detail lost signed debt basis: %v, %v", detail, err)
	}
	reject(pay(card, "1200", "1"), domain.ErrInsufficientBalance)
	reject(pay(loan, "1", "0"), domain.ErrInsufficientBalance)
	wrongCurrency := pay(card, "1", "0")
	wrongCurrency.Principal = mustMoney(t, "1", "USD")
	reject(wrongCurrency, domain.ErrTransferMismatch)

	post(pay(card, "100", "5"), "1095", "-300", "1395", "0", "1395")
	post(purchase("300"), "1095", "0", "1095", "0", "1095")
	post(pay(card, "200", "0"), "895", "-200", "1095", "0", "1095")
	post(purchase("250"), "895", "50", "895", "50", "845")
	post(refund("150"), "895", "-100", "995", "0", "995")
	reject(returnCredit("101", "0"), domain.ErrCardOverpaymentExceeded)
	post(returnCredit("40", "2"), "933", "-60", "993", "0", "993")
	post(returnCredit("60", "0"), "993", "0", "993", "0", "993")

	// Backfill a purchase before a recorded full return. It must fail because
	// the historical return would now consume borrowed money.
	invalidBackfill := purchase("1")
	invalidBackfill.EffectiveAt = historicalInsertionTime(35).Add(time.Hour)
	reject(invalidBackfill, domain.ErrInvalidChange)

	// An earlier purchase changes the stored value at the first overpayment.
	// A later refund keeps the existing full return funded.
	backfill := purchase("1")
	backfill.EffectiveAt = historicalInsertionTime(28).Add(time.Hour)
	// Offset the backfill before the existing full return so later returns
	// stay valid as a batch.
	offset := refund("1")
	offset.EffectiveAt = historicalInsertionTime(34).Add(time.Hour)
	commands := []any{backfill, offset}
	_, token, err := s.PreviewChangesGuardedWith(ctx, func(_ context.Context) ([]any, error) { return commands, nil })
	if err != nil {
		t.Fatal(err)
	}
	_, err = s.RecordChangesGuarded(ctx, commands, domain.NewMutationID().String(), strings.Repeat("ab", 32), token)
	if err != nil {
		t.Fatal(err)
	}
	check("993", "0", "993", "0", "993")
	if _, err = s.FixChange(ctx, overpaymentID, pay(card, "1001", "0")); err != nil {
		t.Fatal(err)
	}
	check("992", "-1", "993", "0", "993")

	closed, _, err := s.BuildDailyValuationSnapshot(ctx, "2026-09-29")
	if err != nil || closed.AssetsAmount.CanonicalAmount() != "1399" || !closed.LiabilitiesAmount.IsZero() || closed.NetWorthAmount.CanonicalAmount() != "1399" {
		t.Fatalf("cross-zero daily snapshot: %+v, %v", closed, err)
	}
	history, err := s.HistoricalOverview(ctx, "2026-09-29", "2026-09-28")
	if err != nil || history.Left.KnownAssets != "1399" || history.Left.KnownLiabilities != "0" {
		t.Fatalf("cross-zero historical overview: %+v, %v", history.Left, err)
	}
	if !slices.ContainsFunc(history.Categories, func(item HistoricalCategoryComparison) bool {
		return item.Role == "asset" && item.Key == domain.BucketCreditCard && item.Left.Amount != nil && *item.Left.Amount == "200"
	}) {
		t.Fatalf("historical asset categories: %+v", history.Categories)
	}
	wealth, err := s.ReadWealthHistory(ctx, "2026-09-29", "2026-09-28")
	if err != nil || wealth.Left.AssetConcentration == nil || wealth.Left.AssetConcentration.Positive != "1399" {
		t.Fatalf("historical asset concentration: %+v, %v", wealth.Left.AssetConcentration, err)
	}
	series, err := s.HistoricalOverviewSeries(ctx, "2026-09-28", "2026-09-29")
	if err != nil || len(series.Points) != 2 || series.Points[1].ScopeChanged || series.Points[1].NetWorth == nil || *series.Points[1].NetWorth != "1399" {
		t.Fatalf("cross-zero trend: %+v, %v", series.Points, err)
	}
	query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-09-29", To: "2026-10-06", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true}
	result, err := s.Analyze(ctx, query)
	if err != nil || result.ReturnAmount == nil || !result.ReturnAmount.IsZero() {
		t.Fatalf("internal principal leaked into investment return: %v, %v", result.ReturnAmount, err)
	}
	totals := map[domain.AttributionBucket]decimal.Decimal{}
	for _, day := range result.Days {
		for key, value := range day.AssetBuckets {
			totals[key] = totals[key].Add(value.Amount())
		}
	}
	if !totals[domain.BucketIncome].IsZero() || !totals[domain.BucketExternalFlow].IsZero() ||
		totals[domain.BucketSpending].String() != "-399" || totals[domain.BucketFee].String() != "-7" {
		t.Fatalf("incorrect period attribution: %v", totals)
	}
	for _, level := range []struct {
		metric              AssetTrendMetric
		opening, firstClose string
	}{
		{TrendAssets, "2200", "1399"},
		{TrendLiabilities, "801", "0"},
		{TrendNetWorth, "1399", "1399"},
	} {
		trend, err := s.AssetTrend(ctx, query, TrendDay, level.metric)
		if err != nil || trend.ValueChange == nil || trend.ValueChange.BeginningValue == nil ||
			trend.ValueChange.BeginningValue.CanonicalAmount() != level.opening || len(trend.Points) == 0 ||
			trend.Points[0].Value == nil || trend.Points[0].Value.CanonicalAmount() != level.firstClose {
			t.Fatalf("cross-zero analysis trend %s: %+v, %v", level.metric, trend, err)
		}
	}
	structure, err := s.AssetStructure(ctx, query, TrendDay)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.ContainsFunc(structure.Points, func(point AssetStructurePoint) bool {
		return point.Date == "2026-09-29" && slices.ContainsFunc(point.Assets, func(item AssetStructureValue) bool {
			return item.Key == domain.BucketCreditCard && item.Amount == "200"
		})
	}) {
		t.Fatalf("overpayment missing from asset structure: %+v", structure.Points)
	}

	post(refund("100"), "992", "-101", "1093", "0", "1093")
	draw := domain.DebtDrawInput{HouseholdID: household, DebtAccountID: card, CashAccountID: bank, Principal: money("150"), EffectiveAt: at}
	drawID := post(draw, "1142", "49", "1142", "49", "1093")
	if _, err := s.UndoChange(ctx, drawID); err != nil {
		t.Fatal(err)
	}
	check("992", "-101", "1093", "0", "1093")
	reopened, err := sqlite.OpenReadOnlyForVerify(db.Path)
	if err != nil {
		t.Fatal(err)
	}
	_ = reopened.Close()
}

func TestCreditCardOverpaymentWithUnavailableFX(t *testing.T) {
	ctx, s, _, db, boot, _ := historicalInsertionFixture(t)
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	owner := []domain.MemberID{boot.Members[0].ID}
	bank, err := s.CreateAccount(ctx, AccountInput{
		Name: "Synthetic local cash", AccountType: "bank_account", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "100", OwnerIDs: owner, IncludeInNetWorth: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	card, err := s.CreateAccount(ctx, AccountInput{
		Name: "Synthetic foreign card", AccountType: "credit_card", BalanceSheetRole: "liability",
		TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "-25.125", OwnerIDs: owner, IncludeInNetWorth: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	detail, err := s.ReadAccountDetail(ctx, card.Account.ID)
	if err != nil || detail.Valuation == nil || detail.Valuation.BaseValue != nil ||
		detail.Valuation.DisplayValue.Value.Amount != "-25.125" {
		t.Fatalf("missing FX lost the native balance or became zero: %+v, %v", detail.Valuation, err)
	}
	view, err := s.Overview(ctx, domain.AccountFilter{})
	if err != nil || view.DisplayValuation.Assets.Total != nil || view.DisplayValuation.Assets.KnownSubtotal == nil ||
		view.DisplayValuation.Assets.KnownSubtotal.Amount != "100" || view.DisplayValuation.Liabilities.Total == nil ||
		view.DisplayValuation.Liabilities.Total.Amount != "0" || view.AssetComposition.MissingCount != 1 {
		t.Fatalf("foreign overpayment must be unpriced on the asset side: %+v, %v", view.DisplayValuation, err)
	}
	before := cashTransferFacts(t, db)
	if _, err = s.AppendAccountValue(ctx, bank.Account.ID, "-1", ""); err == nil {
		t.Fatal("negative cash target was accepted")
	}
	if !reflect.DeepEqual(before, cashTransferFacts(t, db)) {
		t.Fatal("rejected cash target wrote ledger facts")
	}
	if _, err = s.AppendAccountValue(ctx, card.Account.ID, "0", ""); err != nil {
		t.Fatal(err)
	}
	view, err = s.Overview(ctx, domain.AccountFilter{})
	if err != nil || !view.Complete || view.NetWorth.String() != "100" {
		t.Fatalf("settled foreign card must be known zero without FX: %+v, %v", view.DisplayValuation, err)
	}
}

func TestCreditCardOverpaymentClosedDayAssetTrendBoundaries(t *testing.T) {
	ctx, s, _, _, boot, setNow := historicalInsertionFixture(t)
	owner := []domain.MemberID{boot.Members[0].ID}
	bank, err := s.fixtureCreateAccount(ctx, AccountInput{
		Name: "Synthetic bank", AccountType: "bank_account", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "2000", OwnerIDs: owner, IncludeInNetWorth: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	card, err := s.fixtureCreateAccount(ctx, AccountInput{
		Name: "Synthetic card", AccountType: "credit_card", BalanceSheetRole: "liability",
		TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "800", OwnerIDs: owner, IncludeInNetWorth: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	setNow(historicalInsertionTime(28))
	if _, err := s.RecordChange(ctx, domain.DebtPaymentInput{
		HouseholdID: boot.Household.ID, DebtAccountID: card.Account.ID, CashAccountID: bank.Account.ID,
		Principal: mustMoney(t, "1000", "CNY"), EffectiveAt: historicalInsertionTime(26),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: boot.Household.ID, AccountID: card.Account.ID, Reason: domain.ReasonCardPurchase,
		Amount: mustMoney(t, "250", "CNY"), EffectiveAt: historicalInsertionTime(27),
	}); err != nil {
		t.Fatal(err)
	}

	query := domain.AnalysisQuery{
		Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-09-26", To: "2026-09-27",
		Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true,
	}
	for _, tc := range []struct {
		metric  AssetTrendMetric
		opening string
		closes  []string
	}{
		{TrendAssets, "2000", []string{"1200", "1000"}},
		{TrendLiabilities, "800", []string{"0", "50"}},
		{TrendNetWorth, "1200", []string{"1200", "950"}},
	} {
		t.Run(string(tc.metric), func(t *testing.T) {
			trend, err := s.AssetTrend(ctx, query, TrendDay, tc.metric)
			if err != nil || trend.ValueChange == nil || trend.ValueChange.BeginningValue == nil ||
				trend.ValueChange.BeginningValue.CanonicalAmount() != tc.opening || len(trend.Points) != len(tc.closes) {
				t.Fatalf("range beginning: %+v; want %s (%v)", trend, tc.opening, err)
			}
			last := tc.closes[len(tc.closes)-1]
			if trend.ValueChange.EndingValue == nil || trend.ValueChange.EndingValue.CanonicalAmount() != last {
				t.Fatalf("range ending: %+v; want %s", trend.ValueChange, last)
			}
			for i, want := range tc.closes {
				if point := trend.Points[i]; point.Value == nil || point.Value.CanonicalAmount() != want {
					t.Fatalf("trend close %d: %+v; want %s", i, point, want)
				}
			}
		})
	}
	query.To = query.From
	period, err := s.Analyze(ctx, query)
	if err != nil || period.ReturnAmount == nil || !period.ReturnAmount.IsZero() || len(period.Days) != 2 {
		t.Fatalf("internal repayment affected returns: %+v, %v", period, err)
	}
	for _, day := range period.Days {
		if !day.AssetBuckets[domain.BucketExternalFlow].IsZero() || !day.AssetBuckets[domain.BucketIncome].IsZero() {
			t.Fatalf("internal repayment affected external flow or income: %+v", day.AssetBuckets)
		}
	}
}
