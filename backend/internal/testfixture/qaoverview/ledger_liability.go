package qaoverview

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

func populateLedgerLiability(ctx context.Context, app *application.Service, now time.Time) error {
	today := now.UTC().Truncate(24 * time.Hour)
	day := func(offset int) time.Time { return today.AddDate(0, 0, offset).Add(12 * time.Hour) }
	testfixture.SetClock(app, func() time.Time { return day(-7) })
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: HouseholdName, BaseCurrency: "CNY", MemberNames: []string{"Synthetic owner"}, Timezone: "UTC",
	}); err != nil {
		return err
	}
	bootstrap, err := app.Bootstrap(ctx)
	if err != nil {
		return err
	}
	create := func(name, kind, role string) (domain.AccountID, error) {
		record, err := app.CreateAccount(ctx, application.AccountInput{
			Name: name, AccountType: kind, BalanceSheetRole: role, TrackingMode: "balance",
			DefaultCurrency: "USD", InitialAmount: "0", IncludeInNetWorth: true,
			OwnerIDs: []domain.MemberID{bootstrap.Members[0].ID},
		})
		return record.Account.ID, err
	}
	bank, err := create("QA Checking", "bank_account", "asset")
	if err != nil {
		return err
	}
	card, err := create("QA Everyday", "credit_card", "liability")
	if err != nil {
		return err
	}
	archivedCard, err := create("QA Archived", "credit_card", "liability")
	if err != nil {
		return err
	}
	if _, err := app.SetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		return err
	}
	testfixture.SetClock(app, func() time.Time { return now })
	for offset := -7; offset <= -1; offset++ {
		rate := "5"
		if offset >= -2 {
			rate = "6"
		}
		if _, err := app.AppendManualFXQuote(ctx, "USD", "CNY", rate, day(offset).Add(-time.Hour).Format(time.RFC3339)); err != nil {
			return err
		}
	}

	var amounts []domain.Money
	for _, value := range []string{"250", "123.4567", "20", "10", "2.5", "0", "15"} {
		money, err := domain.ParseMoney(value, "USD")
		if err != nil {
			return err
		}
		amounts = append(amounts, money)
	}
	deposit, opening, purchase, refund, fee, zero, archivedOpening := amounts[0], amounts[1], amounts[2], amounts[3], amounts[4], amounts[5], amounts[6]
	h := bootstrap.Household.ID
	for _, command := range []any{
		domain.MoneyAddedInput{HouseholdID: h, AccountID: bank, Amount: deposit, Reason: domain.ReasonIncome, EffectiveAt: day(-6)},
		domain.MoneyAddedInput{HouseholdID: h, AccountID: card, Amount: opening, Reason: domain.ReasonReconciliation, EffectiveAt: day(-5)},
		domain.MoneyAddedInput{HouseholdID: h, AccountID: card, Amount: purchase, Reason: domain.ReasonCardPurchase, EffectiveAt: day(-4)},
		domain.MoneyRemovedInput{HouseholdID: h, AccountID: card, Amount: refund, Reason: domain.ReasonCardRefund, EffectiveAt: day(-3)},
		domain.DebtPaymentInput{HouseholdID: h, DebtAccountID: card, CashAccountID: bank, Principal: purchase, InterestOrFee: &fee, EffectiveAt: day(-2)},
		domain.ValueUpdateInput{HouseholdID: h, AccountID: card, NewValue: zero, Reason: domain.ReasonReconciliation, EffectiveAt: day(-1)},
		domain.MoneyAddedInput{HouseholdID: h, AccountID: archivedCard, Amount: archivedOpening, Reason: domain.ReasonReconciliation, EffectiveAt: day(-1).Add(time.Hour)},
	} {
		if _, err := app.RecordChange(ctx, command); err != nil {
			return err
		}
	}
	if err := app.ArchiveAccount(ctx, archivedCard, true); err != nil {
		return err
	}
	_, err = app.RebuildDerivedData(ctx)
	return err
}
