// This file is overlaid into the pinned NestworthGo application test package.
// The generated database uses NestworthGo's actual schema and write paths.
package application

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/waltwang/nestworth-go/internal/domain"
	"github.com/waltwang/nestworth-go/internal/infrastructure/sqlite"
	"github.com/waltwang/nestworth-go/internal/testfixture/repos"
)

func TestProduceNativeImportWailsFixture(t *testing.T) {
	output := os.Getenv("NESTSALDO_WAILS_IMPORT_FIXTURE")
	if output == "" {
		t.Fatal("NESTSALDO_WAILS_IMPORT_FIXTURE is required")
	}
	ctx := t.Context()
	db, err := sqlite.Open(filepath.Join(t.TempDir(), "synthetic-wails.sqlite"))
	requireImportFixture(t, err)
	defer db.Close()
	service := NewService(repos.New(db))
	now := time.Date(2026, 1, 1, 16, 0, 0, 0, time.UTC) // January 2 at midnight in the ledger.
	service.SetClock(func() time.Time { return now })
	requireImportFixture(t, service.completeBaselineFixture(ctx, OnboardingInput{
		HouseholdName: "Synthetic Wails import", BaseCurrency: "USD", MemberNames: []string{"First owner", "Second owner"},
	}))
	boot, err := service.Bootstrap(ctx)
	requireImportFixture(t, err)
	shares := []domain.OwnershipShare{{MemberID: boot.Members[0].ID, ShareBPS: 6250}, {MemberID: boot.Members[1].ID, ShareBPS: 3750}}
	bank, err := service.fixtureCreateAccount(ctx, AccountInput{
		Name: "Exact cash", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance",
		DefaultCurrency: "USD", InitialAmount: "876543210987.1234", IncludeInNetWorth: true, Ownership: shares,
		InstitutionID: boot.Institutions[0].ID.String(), GroupID: boot.Groups[0].ID.String(),
	})
	requireImportFixture(t, err)
	broker, err := service.fixtureCreateAccount(ctx, AccountInput{
		Name: "Euro brokerage", AccountType: "brokerage", BalanceSheetRole: "asset", TrackingMode: "holdings",
		DefaultCurrency: "EUR", IncludeInNetWorth: true, IncludeInPortfolio: true, Ownership: shares,
	})
	requireImportFixture(t, err)
	property, err := service.fixtureCreateAccount(ctx, AccountInput{
		Name: "Manual asset", AccountType: "property", BalanceSheetRole: "asset", TrackingMode: "manual_value",
		DefaultCurrency: "USD", InitialAmount: "30", IncludeInNetWorth: true, Ownership: shares,
	})
	requireImportFixture(t, err)
	instrument, err := service.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Synthetic EUR fund", Type: "etf", QuoteCurrency: "EUR", QuoteSource: "manual"})
	requireImportFixture(t, err)
	holding, err := service.fixtureCreateHolding(ctx, HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: instrument.ID.String(), Quantity: "2.5"})
	requireImportFixture(t, err)
	_, err = service.fixtureAppendAccountCashValue(ctx, broker.Account.ID, "100", "EUR", "2026-01-01T16:00:00Z")
	requireImportFixture(t, err)
	_, err = service.fixtureSetFXPreference(ctx, "EUR", "USD", "manual")
	requireImportFixture(t, err)
	_, err = service.AppendManualFXQuote(ctx, "EUR", "USD", "1.125", now.Format(time.RFC3339))
	requireImportFixture(t, err)
	_, err = service.AppendManualInstrumentQuote(ctx, instrument.ID, "20.25", now.Format(time.RFC3339), false)
	requireImportFixture(t, err)
	_, err = service.CaptureSyntheticOriginWithCosts(ctx, "Asia/Singapore", map[domain.HoldingID]string{holding.ID: "12.3456"})
	requireImportFixture(t, err)

	_, err = service.SaveLiquidityReservation(ctx, SaveReservationInput{
		Source: domain.AccountValueSourceRef(bank.Account.ID), Label: "Synthetic retired reservation", Amount: "75",
	})
	requireImportFixture(t, err)

	now = now.Add(23*time.Hour + 59*time.Minute) // Still January 2 in Singapore.
	income := domain.MoneyAddedInput{HouseholdID: boot.Household.ID, AccountID: bank.Account.ID,
		Amount: mustMoney(t, "0.0004", "USD"), Reason: domain.ReasonIncome, EffectiveAt: now}
	mutationID, hash := domain.NewMutationID().String(), strings.Repeat("ab", 32)
	first, err := service.RecordChangeWithMutation(ctx, income, mutationID, hash)
	requireImportFixture(t, err)
	retry, err := service.RecordChangeWithMutation(ctx, income, mutationID, hash)
	requireImportFixture(t, err)
	if first.Activity.ID != retry.Activity.ID {
		t.Fatal("Wails idempotency receipt changed the activity ID")
	}
	now = now.Add(2 * time.Minute) // January 3 in Singapore, January 2 in UTC.
	spend, err := service.RecordChange(ctx, domain.MoneyRemovedInput{HouseholdID: boot.Household.ID, AccountID: bank.Account.ID,
		Amount: mustMoney(t, "0.01", "USD"), Reason: domain.ReasonExpense, EffectiveAt: now})
	requireImportFixture(t, err)
	now = now.Add(time.Minute)
	_, err = service.UndoChange(ctx, spend.Activity.ID)
	requireImportFixture(t, err)
	now = now.Add(time.Minute)
	_, err = service.RecordChange(ctx, domain.TradeInput{HouseholdID: boot.Household.ID, SettlementAccountID: broker.Account.ID, HoldingID: holding.ID,
		InstrumentID: instrument.ID, Side: domain.TradeBuy, Quantity: mustQuantity(t, "1.25"), Gross: mustMoney(t, "10", "EUR"), EffectiveAt: now})
	requireImportFixture(t, err)
	now = now.Add(time.Minute)
	update := domain.ValueUpdateInput{HouseholdID: boot.Household.ID, AccountID: property.Account.ID,
		NewValue: mustMoney(t, "40.01", "USD"), Reason: domain.ReasonReconciliation, EffectiveAt: now}
	wrongValue, err := service.RecordChange(ctx, update)
	requireImportFixture(t, err)
	now = now.Add(time.Minute)
	update.NewValue = mustMoney(t, "50.01", "USD")
	_, err = service.FixChange(ctx, wrongValue.Activity.ID, update)
	requireImportFixture(t, err)

	spec := syntheticHistoricalReviewSpec()
	spec.Schedule.Timezone = "Asia/Singapore"
	spec.Predicate = domain.ReviewPredicateNode{
		All: []domain.ReviewPredicateNode{{
			Leaf: &domain.ReviewRuleLeaf{Metric: "cost", Operator: "<", Value: "250", Currency: "EUR", FXMode: "native"},
		}},
	}
	for _, severity := range []string{"p0", "warning", "notice"} {
		_, err := service.CreateReviewRuleV2(ctx, SaveReviewRuleV2Input{
			RuleID: string(domain.NewReviewRuleID()), MutationID: domain.NewMutationID().String(), Name: "Synthetic " + severity,
			Enabled: true, Severity: severity, Spec: spec,
		})
		requireImportFixture(t, err)
	}
	// Exercise the legacy fallback for the two rules without a v23 override.
	_, err = db.SQL.Exec(`DELETE FROM investment_review_rule_priorities WHERE priority <> 'p0';
		INSERT INTO app_configuration(key,value) VALUES
		('settings','{"currency":"CNY","timezone":"system","fx_provider":"frankfurter","quote_cache_ttl":"24h","coingecko_api_key":"synthetic-secret"}'),
		('mcp.connection','synthetic-secret'), ('assistant.credentials.v1','synthetic-secret'),
		('builtin_ai.capability.v1.test','synthetic-secret');`)
	requireImportFixture(t, err)

	now = time.Date(2026, 1, 4, 3, 0, 0, 0, time.UTC)
	_, err = service.RebuildHistoricalSnapshots(ctx, "2026-01-02", "2026-01-03")
	requireImportFixture(t, err)
	_, err = service.ReconcileInvestmentReviewsV2(ctx)
	requireImportFixture(t, err)
	var episodeID string
	var episodeRevision int
	requireImportFixture(t, db.SQL.QueryRow(`SELECT e.id,e.revision FROM investment_review_episodes e
		JOIN investment_review_rule_priorities p ON p.rule_id=e.rule_id WHERE p.priority='p0'`).Scan(&episodeID, &episodeRevision))
	_, err = service.AcknowledgeReviewEpisodeV2(ctx, episodeID, domain.NewMutationID().String(), episodeRevision)
	requireImportFixture(t, err)
	requireImportFixture(t, db.Verify(ctx))
	requireImportFixture(t, db.SnapshotTo(ctx, output))
	verified, err := sqlite.OpenReadOnlyForVerifyContext(ctx, output)
	requireImportFixture(t, err)
	requireImportFixture(t, verified.Close())
}

func requireImportFixture(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
