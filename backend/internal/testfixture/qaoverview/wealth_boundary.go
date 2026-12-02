package qaoverview

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture"
)

// populateWealthBoundary starts a zero-balance account and posts changes just
// before and after a Pacific/Kiritimati midnight while the UTC date stays
// the same. Current activity is distinct from the latest closed day.
func populateWealthBoundary(ctx context.Context, app *application.Service, now time.Time) error {
	const timezone = "Pacific/Kiritimati"
	location, err := time.LoadLocation(timezone)
	if err != nil {
		return err
	}
	local := now.In(location)
	today := time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, location)
	opening := today.AddDate(0, 0, -4).Add(12 * time.Hour)
	midnight := today.AddDate(0, 0, -2)
	testfixture.SetClock(app, func() time.Time { return opening })
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: HouseholdName, BaseCurrency: "CNY", MemberNames: []string{"Synthetic owner"}, Timezone: timezone,
	}); err != nil {
		return err
	}
	bootstrap, err := app.Bootstrap(ctx)
	if err != nil {
		return err
	}
	account, err := app.CreateAccount(ctx, application.AccountInput{
		Name: "Synthetic boundary cash", AccountType: "cash_on_hand", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "0",
		OwnerIDs: []domain.MemberID{bootstrap.Members[0].ID}, IncludeInNetWorth: true,
	})
	if err != nil {
		return err
	}
	testfixture.SetClock(app, func() time.Time { return now })
	for _, item := range []struct {
		amount string
		note   string
		at     time.Time
	}{
		{"12.3456", "Synthetic before ledger midnight", midnight.Add(-time.Second)},
		{"0.0001", "Synthetic after ledger midnight", midnight.Add(time.Second)},
		{"5.0001", "Synthetic current ledger day", now},
	} {
		amount, err := domain.ParseMoney(item.amount, "CNY")
		if err != nil {
			return err
		}
		note := item.note
		if _, err := app.RecordChange(ctx, domain.MoneyAddedInput{
			HouseholdID: bootstrap.Household.ID, AccountID: account.Account.ID, Amount: amount,
			Reason: domain.ReasonContribution, EffectiveAt: item.at, Note: &note,
		}); err != nil {
			return err
		}
	}
	_, err = app.RebuildDerivedData(ctx)
	return err
}
