package qaoverview

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analysis"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

type AssetChangesEvidence struct {
	From          string                  `json:"from"`
	To            string                  `json:"to"`
	ZeroDate      string                  `json:"zeroDate"`
	CashAccountID domain.AccountID        `json:"cashAccountId"`
	USDAccountID  domain.AccountID        `json:"usdAccountId"`
	BrokerageID   domain.AccountID        `json:"brokerageId"`
	InstrumentID  domain.InstrumentID     `json:"instrumentId"`
	TransferID    domain.ActivityID       `json:"transferId"`
	ConversionID  domain.ActivityID       `json:"conversionId,omitempty"`
	Change        analysis.AssetChangeDTO `json:"change"`
	Zero          analysis.AssetChangeDTO `json:"zero"`
}

// populateAssetChanges separates a deposit, transfer, price increase and FX
// increase by book day. A prior flat day supplies a real zero change.
// The balanced case moves the execution difference to an explicit FX conversion,
// while the other case preserves the cash-transfer attribution gap.
func populateAssetChanges(ctx context.Context, app *application.Service, now time.Time, scenario string) (*AssetChangesEvidence, error) {
	balanced := scenario != "asset-changes"
	openingCash, shares, contribution, transferFee := "100", "2", "20", "1"
	if scenario == "asset-changes-compact" {
		openingCash, shares, contribution, transferFee = "10000000000", "200000000", "1230512.02", "1234.56"
	}
	today := now.UTC().Truncate(24 * time.Hour)
	day := func(offset int) time.Time { return today.AddDate(0, 0, offset) }
	opening := day(-7).Add(9 * time.Hour)
	testfixture.SetClock(app, func() time.Time { return opening })
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: HouseholdName, BaseCurrency: "CNY", MemberNames: []string{"Synthetic owner"}, Timezone: "UTC",
	}); err != nil {
		return nil, err
	}
	bootstrap, err := app.Bootstrap(ctx)
	if err != nil {
		return nil, err
	}
	addAccount := func(name, kind, method, currency, openingAmount string) (domain.AccountID, error) {
		result, err := app.CreateAccount(ctx, application.AccountInput{
			Name: name, AccountType: kind, BalanceSheetRole: "asset", TrackingMode: method,
			DefaultCurrency: currency, InitialAmount: openingAmount, IncludeInNetWorth: true,
			OwnerIDs: []domain.MemberID{bootstrap.Members[0].ID},
		})
		return result.Account.ID, err
	}
	cash, err := addAccount("Synthetic CNY cash", "bank_account", "balance", "CNY", openingCash)
	if err != nil {
		return nil, err
	}
	usd, err := addAccount("Synthetic USD cash", "bank_account", "balance", "USD", "0")
	if err != nil {
		return nil, err
	}
	brokerage, err := addAccount("Synthetic USD brokerage", "brokerage", "holdings", "USD", "")
	if err != nil {
		return nil, err
	}
	shortName := "Synthetic equity"
	stock, err := app.CreateInstrument(ctx, application.InstrumentInput{
		Name: "Synthetic USD equity", ShortName: &shortName, Symbol: "SYNUSD",
		Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual",
	})
	if err != nil {
		return nil, err
	}
	if _, err := app.SetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		return nil, err
	}

	testfixture.SetClock(app, func() time.Time { return now })
	for offset := -7; offset <= -1; offset++ {
		price, rate := "10", "5"
		if offset >= -2 {
			price = "12"
		}
		if offset == -1 {
			rate = "6"
		}
		if _, err := app.AppendManualFXQuote(ctx, "USD", "CNY", rate, day(offset).Add(10*time.Hour).Format(time.RFC3339)); err != nil {
			return nil, err
		}
		if _, err := app.AppendManualInstrumentQuote(ctx, stock.ID, price, day(offset).Add(11*time.Hour).Format(time.RFC3339), false); err != nil {
			return nil, err
		}
	}

	quantity, err := domain.ParseQuantity(shares)
	if err != nil {
		return nil, err
	}
	unitCost, err := domain.ParseUnitPrice("10")
	if err != nil {
		return nil, err
	}
	if _, err := app.RecordChange(ctx, domain.PositionImportInput{
		HouseholdID: bootstrap.Household.ID, AccountID: brokerage, InstrumentID: stock.ID,
		Quantity: quantity, UnitCost: &unitCost, Currency: "USD", EffectiveAt: day(-7).Add(12 * time.Hour),
	}); err != nil {
		return nil, err
	}
	deposit, err := domain.ParseMoney(contribution, "CNY")
	if err != nil {
		return nil, err
	}
	if _, err := app.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: bootstrap.Household.ID, AccountID: cash, Amount: deposit,
		Reason: domain.ReasonContribution, EffectiveAt: day(-4).Add(12 * time.Hour),
	}); err != nil {
		return nil, err
	}
	transferAmount, target := "53", usd
	if balanced {
		transferAmount, target = "50", brokerage
	}
	sent, err := domain.ParseMoney(transferAmount, "CNY")
	if err != nil {
		return nil, err
	}
	received, err := domain.ParseMoney("10", "USD")
	if err != nil {
		return nil, err
	}
	fee, err := domain.ParseMoney(transferFee, "CNY")
	if err != nil {
		return nil, err
	}
	transfer, err := app.RecordChange(ctx, domain.CashTransferInput{
		HouseholdID: bootstrap.Household.ID, FromAccountID: cash, ToAccountID: target,
		Sent: sent, Received: received, Fee: &fee, EffectiveAt: day(-3).Add(12 * time.Hour),
	})
	if err != nil {
		return nil, err
	}
	var conversionID domain.ActivityID
	if balanced {
		sold, err := domain.ParseMoney("3", "USD")
		if err != nil {
			return nil, err
		}
		bought, err := domain.ParseMoney("15", "CNY")
		if err != nil {
			return nil, err
		}
		conversion, err := app.RecordChange(ctx, domain.FXConversionInput{
			HouseholdID: bootstrap.Household.ID, AccountID: brokerage,
			Sold: sold, Bought: bought, EffectiveAt: day(-1).Add(12 * time.Hour),
		})
		if err != nil {
			return nil, err
		}
		conversionID = conversion.Activity.ID
	}
	if _, err := app.RebuildDerivedData(ctx); err != nil {
		return nil, err
	}

	evidence := &AssetChangesEvidence{
		From: day(-4).Format(time.DateOnly), To: day(-1).Format(time.DateOnly),
		ZeroDate: day(-5).Format(time.DateOnly), CashAccountID: cash, USDAccountID: usd, BrokerageID: brokerage,
		InstrumentID: stock.ID, TransferID: transfer.Activity.ID, ConversionID: conversionID,
	}
	service := analysis.NewService(app)
	evidence.Change, err = service.AssetChange(ctx, analysis.AnalysisQueryRequest{From: evidence.From, To: evidence.To, IncludeCash: true})
	if err != nil {
		return nil, err
	}
	evidence.Zero, err = service.AssetChange(ctx, analysis.AnalysisQueryRequest{From: evidence.ZeroDate, To: evidence.ZeroDate, IncludeCash: true})
	if err != nil {
		return nil, err
	}
	return evidence, nil
}
