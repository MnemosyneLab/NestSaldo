package qaoverview

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

func populateReconciliation(ctx context.Context, app *application.Service, now time.Time) error {
	zone, err := time.LoadLocation("Asia/Tokyo")
	if err != nil {
		return err
	}
	day := now.In(zone)
	opening := time.Date(day.Year(), day.Month(), day.Day(), 12, 0, 0, 0, zone).AddDate(0, 0, -7)
	testfixture.SetClock(app, func() time.Time { return opening })
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: HouseholdName, BaseCurrency: "CNY", MemberNames: []string{"Synthetic owner"}, Timezone: zone.String(),
	}); err != nil {
		return err
	}
	bootstrap, err := app.Bootstrap(ctx)
	if err != nil {
		return err
	}
	institution, err := app.CreateInstitution(ctx, "QA Bank", domain.InstitutionBank)
	if err != nil {
		return err
	}
	bank, err := app.CreateAccount(ctx, application.AccountInput{
		Name: "QA Deposits", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "holdings",
		DefaultCurrency: "CNY", InstitutionID: institution.ID.String(), IncludeInNetWorth: true,
		OwnerIDs: []domain.MemberID{bootstrap.Members[0].ID},
	})
	if err != nil {
		return err
	}
	for _, entry := range []struct{ name, kind, role, amount string }{
		{"QA Everyday Card", "credit_card", "liability", "250"},
		{"QA Reserve", "bank_account", "asset", "150"},
	} {
		if _, err := app.CreateAccount(ctx, application.AccountInput{
			Name: entry.name, AccountType: entry.kind, BalanceSheetRole: entry.role, TrackingMode: "balance",
			DefaultCurrency: "CNY", InitialAmount: entry.amount, InstitutionID: institution.ID.String(),
			OwnerIDs: []domain.MemberID{bootstrap.Members[0].ID}, IncludeInNetWorth: true,
		}); err != nil {
			return err
		}
	}
	deposit, err := domain.ParseMoney("100000", "CNY")
	if err != nil {
		return err
	}
	if _, err := app.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: bootstrap.Household.ID, AccountID: bank.Account.ID,
		Amount: deposit, Reason: domain.ReasonIncome, EffectiveAt: opening,
	}); err != nil {
		return err
	}
	for _, entry := range []struct {
		name, principal string
		months          int
	}{
		{"QA Fixed Deposit A", "60000", 6},
		{"QA Fixed Deposit B", "10000", 12},
	} {
		maturity := opening.AddDate(0, entry.months, 0).Format(time.DateOnly)
		zero, calendar := 0, "calendar"
		command := application.ProductCommand{Kind: domain.ProductOpOpen, Open: &application.OpenProductCommand{
			AccountID: bank.Account.ID.String(), Currency: "CNY", Principal: entry.principal,
			EffectiveAt: opening.UTC().Format(time.RFC3339),
			Terms: application.ProductTermsInput{Kind: "term_deposit", Name: entry.name,
				StartOn: opening.Format(time.DateOnly), MaturityOn: &maturity, InterestMode: "none"},
			Policy: application.ProductPolicyInput{AccessKind: "on_date", UnlockOn: &maturity,
				SettlementDays: &zero, DayBasis: &calendar, EarlyKind: "not_allowed"},
		}}
		review, err := app.PreviewProductOperation(ctx, command)
		if err != nil {
			return err
		}
		if _, err := app.RecordProductOperation(ctx, command, domain.NewProductOperationID().String(), review.ReviewedStateHash); err != nil {
			return err
		}
	}
	return nil
}
