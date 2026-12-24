package portfolio_test

import (
	"bytes"
	"context"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

func setup(t *testing.T) (*application.Service, string) {
	t.Helper()
	app := apitest.NewService(t)
	ctx := context.Background()
	if err := household.NewService(app).CompleteOnboarding(ctx, household.CompleteOnboardingRequest{
		HouseholdName: "H", BaseCurrency: "USD", MemberNames: []string{"Alice"},
	}); err != nil {
		t.Fatalf("CompleteOnboarding: %v", err)
	}
	bootstrap, err := household.NewService(app).Bootstrap(ctx)
	if err != nil {
		t.Fatalf("Bootstrap: %v", err)
	}
	memberID := bootstrap.Members[0].ID
	accountService := account.NewService(app)
	if _, err := accountService.CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Bank", AccountType: "bank_account", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "USD", IncludeInNetWorth: true, IncludeInPortfolio: true,
		OwnerIDs: []string{memberID}, InitialAmount: "1000",
	}); err != nil {
		t.Fatalf("CreateAccount: %v", err)
	}
	if _, err := accountService.CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Card", AccountType: "credit_card", BalanceSheetRole: "liability",
		TrackingMode: "balance", DefaultCurrency: "USD", IncludeInNetWorth: true,
		OwnerIDs: []string{memberID}, InitialAmount: "200",
	}); err != nil {
		t.Fatalf("CreateAccount (liability): %v", err)
	}
	return app, memberID
}

func TestOverviewComputesNetWorth(t *testing.T) {
	app, _ := setup(t)
	service := portfolio.NewService(app)
	result, err := service.Overview(context.Background(), account.AccountFilterRequest{})
	if err != nil {
		t.Fatalf("Overview: %v", err)
	}
	if result.Assets != "1000" || result.Liabilities != "200" || result.NetWorth != "800" {
		t.Fatalf("Overview = %+v, want assets=1000 liabilities=200 netWorth=800", result)
	}
	if !result.Complete {
		t.Fatalf("Complete = false, want true")
	}
	if len(result.AssetsByType) == 0 {
		t.Fatalf("AssetsByType is empty, want at least one breakdown entry")
	}
	composition := result.AssetComposition
	if composition.Positive != "1000" || composition.Negative != "0" || len(composition.Nodes) != 4 || len(composition.Paths) != 1 ||
		composition.Paths[0].AccountName != "Bank" || composition.Paths[0].Amount != "1000" || composition.Paths[0].InstitutionID != "" {
		t.Fatalf("AssetComposition = %+v, want Bank cash allocation of 1000 with an unassigned institution", composition)
	}
}

func TestOverviewBeforeOnboarding(t *testing.T) {
	app := apitest.NewService(t)
	service := portfolio.NewService(app)
	result, err := service.Overview(context.Background(), account.AccountFilterRequest{})
	if err != nil {
		t.Fatalf("Overview: %v", err)
	}
	if result.Currency != "" || result.AccountCount != 0 {
		t.Fatalf("Overview before onboarding = %+v, want zero value", result)
	}
}

func TestNativeOverviewBreakdownDistinguishesUnavailableZeroAndKnownSubtotal(t *testing.T) {
	app, memberID := setup(t)
	ctx := t.Context()
	accounts := account.NewService(app)
	memberIcon := "shield"
	if _, err := app.EditMember(ctx, domain.MemberID(memberID), application.DirectoryEdit{IconKey: &memberIcon}); err != nil {
		t.Fatal(err)
	}
	group, err := app.CreateGroup(ctx, "Savings", "home")
	if err != nil {
		t.Fatal(err)
	}
	groupID := group.ID.String()
	createInstitution := func(name string) string {
		t.Helper()
		institution, err := app.CreateInstitution(ctx, name, domain.InstitutionBank, "bank-logo:standard-chartered")
		if err != nil {
			t.Fatal(err)
		}
		return institution.ID.String()
	}
	createCash := func(name, institutionID, currency, amount string, groupID *string) {
		t.Helper()
		_, err := accounts.CreateAccount(ctx, account.CreateAccountRequest{
			Name: name, AccountType: "bank_account", BalanceSheetRole: "asset",
			TrackingMode: "balance", DefaultCurrency: currency, IncludeInNetWorth: true,
			InstitutionID: &institutionID, GroupID: groupID, OwnerIDs: []string{memberID}, InitialAmount: amount,
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	unavailableID := createInstitution("Unavailable")
	zeroID := createInstitution("Known zero")
	mixedID := createInstitution("Mixed")
	createCash("Foreign only", unavailableID, "EUR", "50", nil)
	createCash("True zero", zeroID, "USD", "0", &groupID)
	createCash("Domestic part", mixedID, "USD", "100", nil)
	createCash("Foreign part", mixedID, "EUR", "25", nil)

	service := portfolio.NewService(app)
	native, err := service.NativeOverview(ctx, account.AccountFilterRequest{})
	if err != nil {
		t.Fatal(err)
	}
	encoded, err := jsoncodec.Marshal(native)
	if err != nil {
		t.Fatal(err)
	}
	var decoded portfolio.NativeOverviewDTO
	if err := jsoncodec.Unmarshal(encoded, &decoded); err != nil {
		t.Fatal(err)
	}
	find := func(rows []portfolio.OverviewBreakdownDTO, key string) portfolio.OverviewBreakdownDTO {
		t.Helper()
		for _, row := range rows {
			if row.Key == key {
				return row
			}
		}
		t.Fatalf("breakdown missing key %q: %+v", key, rows)
		return portfolio.OverviewBreakdownDTO{}
	}
	assertCoverage := func(row portfolio.OverviewBreakdownDTO, amount string, known bool, missing int) {
		t.Helper()
		if row.Amount != amount || row.HasKnownValue != known || row.MissingCount != missing {
			t.Errorf("%s = %+v, want amount=%s known=%t missing=%d", row.Label, row, amount, known, missing)
		}
	}
	assertCoverage(find(decoded.ByInstitution, unavailableID), "0", false, 1)
	for _, rows := range [][]portfolio.OverviewBreakdownDTO{decoded.ByInstitution, decoded.ByGroup} {
		for _, row := range rows {
			if row.Key == zeroID || row.Key == groupID {
				t.Fatalf("zero-only breakdown included: %+v", row)
			}
		}
	}
	assertCoverage(find(decoded.ByInstitution, mixedID), "100", true, 1)
	assertCoverage(find(decoded.ByGroup, "unassigned"), "1100", true, 2)
	assertCoverage(find(decoded.ByMember, memberID), "1100", true, 2)
	assertCoverage(find(decoded.ByAccountType, "bank_account"), "1100", true, 2)
	for _, check := range []struct{ actual, expected string }{
		{find(decoded.ByInstitution, mixedID).IconKey, "bank-logo:standard-chartered"},
		{find(decoded.ByMember, memberID).IconKey, memberIcon},
		{find(decoded.ByAccountType, "bank_account").IconKey, "bank"},
	} {
		if check.actual != check.expected {
			t.Errorf("breakdown icon = %q, want %q", check.actual, check.expected)
		}
	}

	legacy, err := service.Overview(ctx, account.AccountFilterRequest{})
	if err != nil {
		t.Fatal(err)
	}
	encodedLegacy, err := jsoncodec.Marshal(legacy)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(encodedLegacy, []byte(`"hasKnownValue"`)) {
		t.Errorf("legacy overview unexpectedly exposes native coverage")
	}
}

func TestOverviewSummariesUpcomingWindow(t *testing.T) {
	app, _ := setup(t)
	result, err := portfolio.NewService(app).OverviewSummaries(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	today, err := time.Parse(time.DateOnly, result.LocalDate)
	if err != nil {
		t.Fatal(err)
	}
	if result.Upcoming.WindowStartOn != result.LocalDate ||
		result.Upcoming.WindowEndOn != today.AddDate(0, 0, 30).Format(time.DateOnly) {
		t.Fatalf("inconsistent upcoming window: %+v", result)
	}
	encoded, err := jsoncodec.Marshal(result)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(encoded, []byte(`"liquidity"`)) {
		t.Fatalf("unexpected funds summary in %s", encoded)
	}
}

func TestPortfolioValuation(t *testing.T) {
	app, _ := setup(t)
	service := portfolio.NewService(app)
	result, err := service.Portfolio(context.Background(), account.AccountFilterRequest{})
	if err != nil {
		t.Fatalf("Portfolio: %v", err)
	}
	if len(result.Accounts) != 0 {
		t.Fatalf("Accounts = %+v, want none (cash-only bank accounts are excluded from Portfolio)", result.Accounts)
	}
}

func TestNetWorthTrendOnFirstDay(t *testing.T) {
	app, _ := setup(t)
	service := portfolio.NewService(app)
	result, err := service.NetWorthTrend(context.Background(), "30d")
	if err != nil {
		t.Fatalf("NetWorthTrend: %v", err)
	}
	if result.Currency != "USD" {
		t.Fatalf("Currency = %q, want USD", result.Currency)
	}
	if len(result.Points) != 1 || !result.Points[0].Current {
		t.Fatalf("Points = %+v, want current first-day point", result.Points)
	}
}

func TestPortfolioTrendOnFirstDay(t *testing.T) {
	app, _ := setup(t)
	service := portfolio.NewService(app)
	result, err := service.PortfolioTrend(context.Background(), "30d")
	if err != nil {
		t.Fatalf("PortfolioTrend: %v", err)
	}
	if result.Currency != "USD" || len(result.Points) != 1 || !result.Points[0].Current {
		t.Fatalf("PortfolioTrend = %+v, want current first-day point", result)
	}
}

// Unknown trend ranges fail at ParseTrendRange on the Desktop boundary, even
// for a newly initialized ledger. The frontend catalog is the only source of
// range buttons, so an unknown value is a client bug rather than a
// pass-through.
func TestNetWorthTrendRejectsUnknownRange(t *testing.T) {
	app, _ := setup(t)
	service := portfolio.NewService(app)
	_, err := service.NetWorthTrend(context.Background(), "not-a-range")
	if err == nil {
		t.Fatal("NetWorthTrend accepted an unknown range")
	}
	wireErr, ok := apierror.Parse(err.Error())
	if !ok {
		t.Fatalf("error is not a parseable WireError: %v", err)
	}
	if wireErr.Code != "validation" || wireErr.Field != "range" {
		t.Fatalf("error = %+v, want validation/range", wireErr)
	}
}

// Verify exact assets, liabilities, and net worth for a two-owner household.
func TestOverviewMultiOwnerFixture(t *testing.T) {
	app := apitest.NewService(t)
	ctx := context.Background()
	if err := household.NewService(app).CompleteOnboarding(ctx, household.CompleteOnboardingRequest{
		HouseholdName: "The Tans", BaseCurrency: "USD", MemberNames: []string{"Alice", "Bob"},
	}); err != nil {
		t.Fatalf("CompleteOnboarding: %v", err)
	}
	bootstrap, err := household.NewService(app).Bootstrap(ctx)
	if err != nil {
		t.Fatalf("Bootstrap: %v", err)
	}
	alice, bob := bootstrap.Members[0].ID, bootstrap.Members[1].ID
	accountService := account.NewService(app)
	if _, err := accountService.CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Joint Savings", AccountType: "bank_account", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "USD", IncludeInNetWorth: true,
		OwnerIDs: []string{alice, bob}, OwnershipPercentages: []string{"60", "40"}, InitialAmount: "1000",
	}); err != nil {
		t.Fatalf("CreateAccount (joint savings): %v", err)
	}
	if _, err := accountService.CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Credit Card", AccountType: "credit_card", BalanceSheetRole: "liability",
		TrackingMode: "balance", DefaultCurrency: "USD", IncludeInNetWorth: true,
		OwnerIDs: []string{alice}, InitialAmount: "300",
	}); err != nil {
		t.Fatalf("CreateAccount (credit card): %v", err)
	}

	service := portfolio.NewService(app)
	result, err := service.Overview(ctx, account.AccountFilterRequest{})
	if err != nil {
		t.Fatalf("Overview: %v", err)
	}
	if result.Assets != "1000" || result.Liabilities != "300" || result.NetWorth != "700" {
		t.Fatalf("Overview = %+v, want assets=1000 liabilities=300 netWorth=700", result)
	}
	if !result.Complete {
		t.Fatalf("Complete = false, want true")
	}
	byMember := map[string]string{}
	for _, item := range result.ByMember {
		byMember[item.Label] = item.Amount
	}
	if byMember["Alice"] != "600" || byMember["Bob"] != "400" {
		t.Fatalf("ByMember = %+v, want Alice=600 Bob=400 (60/40 split of the 1000 asset)", result.ByMember)
	}
	if len(result.AssetsByType) != 1 || result.AssetsByType[0].Key != "cash" || result.AssetsByType[0].Amount != "1000" {
		t.Fatalf("AssetsByType = %+v, want cash=1000", result.AssetsByType)
	}
	if len(result.LiabilitiesByType) != 1 || result.LiabilitiesByType[0].Key != "credit_card" || result.LiabilitiesByType[0].Amount != "300" {
		t.Fatalf("LiabilitiesByType = %+v, want credit_card=300", result.LiabilitiesByType)
	}
	if len(result.ByAccountType) != 1 || result.ByAccountType[0].Key != "bank_account" || result.ByAccountType[0].Amount != "1000" {
		t.Fatalf("ByAccountType = %+v, want bank_account=1000", result.ByAccountType)
	}
}

func TestOverviewDTORoundTripsAsJSON(t *testing.T) {
	app, _ := setup(t)
	service := portfolio.NewService(app)
	result, err := service.Overview(context.Background(), account.AccountFilterRequest{})
	if err != nil {
		t.Fatalf("Overview: %v", err)
	}
	encoded, err := jsoncodec.Marshal(result)
	if err != nil {
		t.Fatalf("jsoncodec.Marshal: %v", err)
	}
	var decoded portfolio.OverviewDTO
	if err := jsoncodec.Unmarshal(encoded, &decoded); err != nil {
		t.Fatalf("jsoncodec.Unmarshal: %v", err)
	}
	if decoded.NetWorth != "800" {
		t.Fatalf("round-tripped NetWorth = %q, want 800", decoded.NetWorth)
	}
	if len(decoded.AssetComposition.Nodes) < 2 {
		t.Fatalf("expected AssetComposition nodes, got %+v", decoded.AssetComposition)
	}
	if decoded.AssetComposition.Nodes[0].ShareRatio != "" {
		t.Fatalf("root node ShareRatio = %q, want empty", decoded.AssetComposition.Nodes[0].ShareRatio)
	}
	for _, node := range decoded.AssetComposition.Nodes[1:] {
		if node.ShareRatio != "1" {
			t.Fatalf("single-branch node %s ShareRatio = %q, want 1", node.ID, node.ShareRatio)
		}
	}
}
