// Package qaoverview builds isolated synthetic ledgers for native overview QA.
package qaoverview

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/marketdata"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

const (
	DatabaseName  = "ledger.sqlite3"
	SettingsName  = "preferences.json"
	HouseholdName = "Synthetic native overview QA"
)

type Evidence struct {
	Scenario     string                                `json:"scenario"`
	Database     string                                `json:"database"`
	Settings     string                                `json:"settings"`
	Overview     portfolio.NativeOverviewDTO           `json:"overview"`
	Trend        portfolio.NetWorthTrendDTO            `json:"trend"`
	Health       *marketdata.MarketDataHealthReportDTO `json:"health,omitempty"`
	AssetChanges *AssetChangesEvidence                 `json:"assetChanges,omitempty"`
}

// Seed creates a fresh directory. It never opens or overwrites existing data.
func Seed(ctx context.Context, directory, scenario string, now time.Time) (Evidence, error) {
	if !filepath.IsAbs(directory) {
		return Evidence{}, fmt.Errorf("an absolute path to a new QA directory is required")
	}
	switch scenario {
	case "complete", "partial", "composition", "asset-chart-layout", "empty", "accounts-empty", "activity-page", "activity-scroll", "activity-funding", "ledger-liability", "reconciliation", "investment-trades", "return-trend-scroll",
		"maintenance-manual", "maintenance-blocked", "maintenance-snapshot", "maintenance-scroll", "wealth-boundary", "asset-changes", "asset-changes-balanced", "asset-changes-compact":
	default:
		return Evidence{}, fmt.Errorf("unknown native QA scenario %q", scenario)
	}
	if err := os.Mkdir(directory, 0700); err != nil {
		return Evidence{}, err
	}
	result := Evidence{Scenario: scenario, Database: filepath.Join(directory, DatabaseName), Settings: filepath.Join(directory, SettingsName)}
	db, err := sqlite.Open(result.Database)
	if err != nil {
		return Evidence{}, err
	}
	defer db.Close()
	prefs, err := settings.PresentationJSON(settings.Default())
	if err != nil {
		return Evidence{}, err
	}
	if err := os.WriteFile(result.Settings, prefs, 0600); err != nil {
		return Evidence{}, err
	}

	app := testfixture.NewService(&testfixture.BaselineRepository{Repository: testfixture.Repository(db)})
	switch scenario {
	case "ledger-liability":
		app = testfixture.NewService(testfixture.Repository(db))
		if err := populateLedgerLiability(ctx, app, now); err != nil {
			return Evidence{}, err
		}
	case "reconciliation":
		app = testfixture.NewService(testfixture.Repository(db))
		if err := populateReconciliation(ctx, app, now); err != nil {
			return Evidence{}, err
		}
	case "asset-changes", "asset-changes-balanced", "asset-changes-compact":
		app = testfixture.NewService(testfixture.Repository(db))
		result.AssetChanges, err = populateAssetChanges(ctx, app, now, scenario)
		if err != nil {
			return Evidence{}, err
		}
	case "wealth-boundary":
		app = testfixture.NewService(testfixture.Repository(db))
		if err := populateWealthBoundary(ctx, app, now); err != nil {
			return Evidence{}, err
		}
	case "accounts-empty":
		native := testfixture.NewService(testfixture.Repository(db))
		testfixture.SetClock(native, func() time.Time { return now })
		if err := native.CompleteOnboarding(ctx, application.OnboardingInput{
			HouseholdName: HouseholdName, BaseCurrency: "CNY", MemberNames: []string{"Synthetic owner"}, Timezone: "UTC",
		}); err != nil {
			return Evidence{}, err
		}
	case "complete", "partial", "composition", "asset-chart-layout", "activity-page", "activity-scroll", "activity-funding", "investment-trades", "return-trend-scroll",
		"maintenance-manual", "maintenance-blocked", "maintenance-snapshot", "maintenance-scroll":
		if err := populate(ctx, app, scenario, now); err != nil {
			return Evidence{}, err
		}
	}
	testfixture.SetClock(app, func() time.Time { return now })
	switch scenario {
	case "maintenance-manual", "maintenance-blocked", "maintenance-snapshot", "maintenance-scroll":
		report, err := app.ScanMarketDataHealth(ctx)
		if err != nil {
			return Evidence{}, err
		}
		dto := marketdata.HealthReportDTO(report)
		result.Health = &dto
	}
	service := portfolio.NewService(app)
	result.Overview, err = service.NativeOverview(ctx, account.AccountFilterRequest{})
	if err != nil {
		return Evidence{}, err
	}
	result.Trend, err = service.NetWorthTrend(application.WithReadOnlyTrend(ctx), "30d")
	if err != nil {
		return Evidence{}, err
	}
	marker, err := jsoncodec.Marshal(scenario)
	if err != nil {
		return Evidence{}, err
	}
	if err := sqlite.NewConfigurationRepository(db).SaveConfiguration("qa.native_overview", marker); err != nil {
		return Evidence{}, err
	}
	if err := db.CheckpointWAL(ctx); err != nil {
		return Evidence{}, err
	}
	// A finished fixture can be opened by the QA app from a read-only folder.
	var journal string
	if err := db.SQL.QueryRowContext(ctx, "PRAGMA journal_mode=DELETE").Scan(&journal); err != nil {
		return Evidence{}, err
	}
	if journal != "delete" {
		return Evidence{}, fmt.Errorf("could not seal synthetic QA ledger")
	}
	return result, nil
}

func populate(ctx context.Context, app *application.Service, scenario string, now time.Time) error {
	day := now.UTC().Truncate(24 * time.Hour)
	openingDays := 12
	switch scenario {
	case "activity-scroll":
		openingDays = 18
	case "return-trend-scroll":
		openingDays = 46
	}
	opening := day.AddDate(0, 0, -openingDays).Add(12 * time.Hour)
	testfixture.SetClock(app, func() time.Time { return opening })
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{HouseholdName: HouseholdName, BaseCurrency: "CNY", MemberNames: []string{"Synthetic owner"}}); err != nil {
		return err
	}
	initial, err := app.Bootstrap(ctx)
	if err != nil {
		return err
	}
	broker, err := app.CreateInstitution(ctx, "Broker A", domain.InstitutionBrokerage)
	if err != nil {
		return err
	}
	bank, err := app.CreateInstitution(ctx, "Bank B", domain.InstitutionBank)
	if err != nil {
		return err
	}
	addAccount := func(name, typ, role, mode, currency, institution, amount string) (domain.AccountID, error) {
		row, err := testfixture.CreateAccount(app, ctx, application.AccountInput{
			Name: name, AccountType: typ, BalanceSheetRole: role, TrackingMode: mode,
			DefaultCurrency: currency, InstitutionID: institution, InitialAmount: amount,
			OwnerIDs: []domain.MemberID{initial.Members[0].ID}, IncludeInNetWorth: true,
		})
		return row.Account.ID, err
	}
	mixed, err := addAccount("Savings", "brokerage", "asset", "holdings", "CNY", broker.ID.String(), "")
	if err != nil {
		return err
	}
	bankAccount, err := addAccount("Savings", "bank_account", "asset", "balance", "CNY", bank.ID.String(), "20")
	if err != nil {
		return err
	}
	if _, err := addAccount("Zero balance", "bank_account", "asset", "balance", "CNY", "", "0"); err != nil {
		return err
	}
	if _, err := addAccount("Credit card", "credit_card", "liability", "balance", "USD", "", "1"); err != nil {
		return err
	}
	if scenario == "composition" {
		for _, account := range []struct{ typ, role, tracking, amount string }{
			{"other", "liability", "balance", "7.50"},
			{"property", "asset", "manual_value", "70"},
			{"vehicle", "asset", "manual_value", "31.5"},
			{"collectible", "asset", "manual_value", "0.0001"},
			{"pension", "asset", "manual_value", "12"},
			{"other", "asset", "balance", "14"},
			{"receivable", "asset", "balance", "0"},
		} {
			if _, err := addAccount("Synthetic "+account.typ+" "+account.role,
				account.typ, account.role, account.tracking, "CNY", "", account.amount); err != nil {
				return err
			}
		}
	}
	if scenario == "activity-funding" {
		if _, err := addAccount("QA USD Cash", "bank_account", "asset", "balance", "USD", bank.ID.String(), "0"); err != nil {
			return err
		}
	}
	if scenario == "investment-trades" {
		if _, err := addAccount("Synthetic reserve brokerage", "brokerage", "asset", "holdings", "CNY", broker.ID.String(), ""); err != nil {
			return err
		}
	}
	if _, err := testfixture.AppendAccountCashValue(app, ctx, mixed, "40", "CNY", opening.Format(time.RFC3339)); err != nil {
		return err
	}
	addHolding := func(name, kind, source string) (domain.InstrumentID, domain.HoldingID, error) {
		stock, err := testfixture.CreateInstrument(app, ctx, application.InstrumentInput{Name: name, Type: kind, QuoteCurrency: "CNY", QuoteSource: source})
		if err != nil {
			return "", "", err
		}
		holding, err := testfixture.CreateHolding(app, ctx, application.HoldingInput{AccountID: mixed.String(), InstrumentID: stock.ID.String(), Quantity: "1", UnitCost: "1"})
		return stock.ID, holding.ID, err
	}
	addStock := func(name, source string) (domain.InstrumentID, domain.HoldingID, error) {
		return addHolding(name, "stock", source)
	}
	first, firstHolding, err := addStock("Synthetic Equity A", "manual")
	if err != nil {
		return err
	}
	second, secondHolding, err := addStock("Synthetic Equity B", "manual")
	if err != nil {
		return err
	}
	if _, err := app.SetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		return err
	}
	if scenario == "maintenance-manual" {
		if _, err := app.SetFXPreference(ctx, "EUR", "CNY", "manual"); err != nil {
			return err
		}
	}
	costs := map[domain.HoldingID]string{firstHolding: "1", secondHolding: "1"}
	type fixtureQuote struct {
		instrument domain.InstrumentID
		price      string
	}
	var layoutQuotes []fixtureQuote
	if scenario == "asset-chart-layout" {
		for _, asset := range []struct{ name, kind, price string }{
			{"合成全球多元资产配置长期指数基金测试", "etf", "720"},
			{"Synthetic International Diversified Income Allocation Fund", "mutual_fund", "380"},
			{"Synthetic Digital Asset", "crypto", "220"},
			{"Synthetic Government Bond", "bond", "145"},
			{"Synthetic Gold", "precious_metal", "100"},
			{"Synthetic Fixed-Term Product", "bank_investment_product", "64"},
			{"Synthetic Other Position", "other", "26"},
			{"SyntheticEqualWeightEquityPosition", "stock", "40"},
			{"Synthetic Tiny Position", "stock", "0.25"},
		} {
			instrument, holding, err := addHolding(asset.name, asset.kind, "manual")
			if err != nil {
				return err
			}
			costs[holding] = "1"
			layoutQuotes = append(layoutQuotes, fixtureQuote{instrument, asset.price})
		}
	}
	if _, err := testfixture.CaptureSyntheticOriginWithCosts(app, ctx, "UTC", costs); err != nil {
		return err
	}
	testfixture.SetClock(app, func() time.Time { return now })
	if _, err := app.AppendManualFXQuote(ctx, "USD", "CNY", "5", opening.Format(time.RFC3339)); err != nil {
		return err
	}
	if _, err := app.AppendManualFXQuote(ctx, "USD", "CNY", "5", day.AddDate(0, 0, -2).Add(10*time.Hour).Format(time.RFC3339)); err != nil {
		return err
	}
	// Provide observed closes across the visible range, with a final 20 + 40 stock value.
	prices := []string{"12", "13", "12", "15", "15", "14", "17", "16", "18", "17", "19", "20"}
	if scenario == "return-trend-scroll" {
		for len(prices) < openingDays {
			prices = append(prices, "20")
		}
	}
	for offset, price := range prices {
		date := opening.AddDate(0, 0, offset).Format(time.DateOnly)
		if _, err := app.AppendManualInstrumentQuote(ctx, first, price, date, false); err != nil {
			return err
		}
		if _, err := app.AppendManualInstrumentQuote(ctx, second, "40", date, false); err != nil {
			return err
		}
	}
	for _, quote := range layoutQuotes {
		if _, err := app.AppendManualInstrumentQuote(ctx, quote.instrument, quote.price, opening.Format(time.DateOnly), false); err != nil {
			return err
		}
	}
	if scenario == "partial" || scenario == "maintenance-manual" {
		testfixture.SetClock(app, func() time.Time { return day.AddDate(0, 0, -1).Add(9 * time.Hour) })
		if _, _, err := addStock("Synthetic equity without a quote", "manual"); err != nil {
			return err
		}
		if _, err := addAccount("Foreign cash", "bank_account", "asset", "balance", "EUR", bank.ID.String(), "20"); err != nil {
			return err
		}
	}
	if scenario == "maintenance-scroll" {
		testfixture.SetClock(app, func() time.Time { return day.AddDate(0, 0, -1).Add(9 * time.Hour) })
		for index := range 16 {
			if _, _, err := addStock(fmt.Sprintf("Synthetic unpriced equity %02d", index+1), "manual"); err != nil {
				return err
			}
		}
	}
	testfixture.SetClock(app, func() time.Time { return now })
	if scenario == "composition" {
		at := day.Add(time.Hour)
		testfixture.SetClock(app, func() time.Time { return at })
		if _, err := addAccount("Synthetic insurance without an FX rate", "insurance_policy", "asset", "manual_value", "EUR", "", "9"); err != nil {
			return err
		}
		fund, err := testfixture.CreateInstrument(app, ctx, application.InstrumentInput{
			Name: "Synthetic provisional ETF", Type: "etf", QuoteCurrency: "CNY", QuoteSource: "agent",
		})
		if err != nil {
			return err
		}
		if _, err := testfixture.CreateHolding(app, ctx, application.HoldingInput{
			AccountID: mixed.String(), InstrumentID: fund.ID.String(), Quantity: "1", UnitCost: "1",
		}); err != nil {
			return err
		}
		testfixture.SetClock(app, func() time.Time { return now })
		if _, err := app.ImportAgentMarketData(ctx, "2a91aef9-1798-4ba9-bdda-c6aa6af7e39e",
			application.AgentMarketDataInput{Items: []application.AgentMarketDataItem{{
				InstrumentID: fund.ID.String(), Currency: "CNY", Value: "21.25", Kind: "latest",
				QuotedAt: now.Add(-time.Minute).Format(time.RFC3339), SourceTitle: "Synthetic QA quote",
			}}}); err != nil {
			return err
		}
	}
	if scenario == "maintenance-blocked" {
		if _, _, err := addStock("Synthetic agent-only equity", "agent"); err != nil {
			return err
		}
	}
	if scenario == "activity-page" {
		amount, err := domain.ParseMoney("0.01", "CNY")
		if err != nil {
			return err
		}
		at := day.AddDate(0, 0, -1).Add(14 * time.Hour)
		// One extra activity beyond the 60-row native page exercises Load more.
		for index := range 61 {
			note := fmt.Sprintf("Synthetic paging deposit %02d", index+1)
			if _, err := app.RecordChange(ctx, domain.MoneyAddedInput{
				HouseholdID: initial.Household.ID, AccountID: bankAccount, Amount: amount, Reason: domain.ReasonContribution,
				EffectiveAt: at.Add(time.Duration(index) * time.Second), Note: &note,
			}); err != nil {
				return err
			}
		}
	}
	if scenario == "activity-scroll" {
		amount, err := domain.ParseMoney("0.01", "CNY")
		if err != nil {
			return err
		}
		for index := range 240 {
			at := day.AddDate(0, 0, -1-index/15).Add(14*time.Hour + time.Duration(index%15)*time.Minute)
			note := fmt.Sprintf("Synthetic scroll deposit %03d", index+1)
			if index%3 != 0 {
				note += " with a transaction note that wraps when the activity list shares the window with a detail pane."
			}
			if _, err := app.RecordChange(ctx, domain.MoneyAddedInput{
				HouseholdID: initial.Household.ID, AccountID: bankAccount, Amount: amount, Reason: domain.ReasonContribution,
				EffectiveAt: at, Note: &note,
			}); err != nil {
				return err
			}
		}
	}
	if _, err := app.RebuildDerivedData(ctx); err != nil {
		return err
	}
	if scenario == "maintenance-snapshot" {
		// Correct a closed day's quote after creating its snapshot. The
		// derived repair must append one genuinely changed revision.
		date := day.AddDate(0, 0, -1).Format(time.DateOnly)
		if _, err := app.AppendManualInstrumentQuote(ctx, first, "20.25", date, false); err != nil {
			return err
		}
	}
	return nil
}
