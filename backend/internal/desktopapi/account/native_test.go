package account_test

import (
	"errors"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestNativeAccountOptionsUseOnboardingDefaults(t *testing.T) {
	ctx := t.Context()
	app := apitest.NewService(t)
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{HouseholdName: "Defaults", BaseCurrency: "USD", MemberNames: []string{"Owner"}}); err != nil {
		t.Fatal(err)
	}
	service := account.NewService(app)
	options, err := service.Options(ctx)
	if err != nil || len(options.Institutions) != 1 || len(options.Groups) != 1 {
		t.Fatalf("onboarding options = %+v, %v", options, err)
	}
	institution, group := options.Institutions[0].ID, options.Groups[0].ID
	if options.DefaultInstitutionID != institution || options.DefaultGroupID != group {
		t.Fatalf("missing onboarding defaults: %+v", options)
	}
	if _, err := app.UpdateInstitution(ctx, domain.InstitutionID(institution), "Renamed bank"); err != nil {
		t.Fatal(err)
	}
	if _, err := app.UpdateGroup(ctx, domain.GroupID(group), "Renamed group"); err != nil {
		t.Fatal(err)
	}
	if _, err := app.CreateInstitution(ctx, "Default institution", domain.InstitutionOther); err != nil {
		t.Fatal(err)
	}
	if _, err := app.CreateGroup(ctx, "Default group"); err != nil {
		t.Fatal(err)
	}
	options, err = service.Options(ctx)
	if err != nil || options.DefaultInstitutionID != institution || options.DefaultGroupID != group {
		t.Fatalf("renaming changed the default identity: %+v, %v", options, err)
	}
	if err := app.ArchiveInstitution(ctx, domain.InstitutionID(institution), true); err != nil {
		t.Fatal(err)
	}
	if err := app.ArchiveGroup(ctx, domain.GroupID(group), true); err != nil {
		t.Fatal(err)
	}
	options, err = service.Options(ctx)
	if err != nil || options.DefaultInstitutionID != "" || options.DefaultGroupID != "" || len(options.Institutions) != 2 || len(options.Groups) != 2 {
		t.Fatalf("archived defaults should stay in the edit options without being selected: %+v, %v", options, err)
	}
}

func TestNativeMemberFilterPreservesFullAccountAndInstitutionAmounts(t *testing.T) {
	ctx := t.Context()
	app, members := onboardedApp(t)
	service := account.NewService(app)
	request := account.CreateAccountRequest{
		Name: "Shared bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance",
		DefaultCurrency: "USD", InitialAmount: "100000", IncludeInNetWorth: true,
		OwnerIDs: []string{members[0].ID, members[1].ID},
	}
	preview, err := account.PreviewOwnership(request)
	if err != nil || len(preview) != 2 {
		t.Fatalf("preview = %+v, %v", preview, err)
	}
	if _, err := service.CreateAccount(ctx, request); err != nil {
		t.Fatal(err)
	}
	for i, member := range members {
		list, err := service.GroupedRows(ctx, account.GroupedListRequest{Filter: account.AccountFilterRequest{MemberID: &member.ID}})
		if err != nil || len(list.Rows) != 1 || len(list.Groups) != 1 {
			t.Fatalf("member list = %+v, %v", list, err)
		}
		row, group := list.Rows[0], list.Groups[0]
		if preview[i].MemberID != member.ID || preview[i].ShareBPS != 5000 ||
			preview[i].OpeningAmount == nil || preview[i].OpeningAmount.Amount != "50000" ||
			row.MemberBaseValue == nil || row.MemberBaseValue.Amount != "50000" || row.MemberBaseValue.Currency != "USD" ||
			row.BaseValue == nil || row.BaseValue.Amount != "100000" || group.Total == nil || group.Total.Amount != "100000" {
			t.Fatalf("owner %+v, account %+v, group %+v", preview[i], row, group)
		}
	}
	rows, err := service.ListRows(ctx, account.AccountFilterRequest{})
	if err != nil || len(rows) != 1 || rows[0].MemberBaseValue != nil {
		t.Fatalf("unfiltered rows = %+v, %v", rows, err)
	}
	// The member list also contains excluded accounts and debts, while the
	// overview only allocates included assets to its member breakdown.
	request.Name, request.InitialAmount = "Outside net worth", "200"
	request.OwnershipPercentages = []string{"75", "25"}
	request.IncludeInNetWorth = false
	if _, err := service.CreateAccount(ctx, request); err != nil {
		t.Fatal(err)
	}
	request.Name, request.AccountType, request.BalanceSheetRole = "Card", "credit_card", "liability"
	request.InitialAmount, request.IncludeInNetWorth = "100", true
	if _, err := service.CreateAccount(ctx, request); err != nil {
		t.Fatal(err)
	}
	rows, err = service.ListRows(ctx, account.AccountFilterRequest{MemberID: &members[0].ID})
	if err != nil || len(rows) != 3 {
		t.Fatalf("all held accounts = %+v, %v", rows, err)
	}
	want := map[string]string{"Shared bank": "50000", "Outside net worth": "150", "Card": "-75"}
	for _, row := range rows {
		if row.MemberBaseValue == nil || row.MemberBaseValue.Amount != want[row.Account.Name] ||
			row.Account.IncludeInNetWorth != (row.Account.Name != "Outside net worth") {
			t.Fatalf("member share or inclusion mismatch: %+v", row)
		}
	}
	overview, err := app.Overview(ctx, domain.AccountFilter{})
	if err != nil || len(overview.ByMember) != 2 || overview.ByMember[0].Amount.String() != "50000" ||
		overview.ByMember[1].Amount.String() != "50000" || overview.NetWorth.String() != "99900" {
		t.Fatalf("member breakdown = %+v, net worth = %s, %v", overview.ByMember, overview.NetWorth, err)
	}
}

func TestNativeOwnershipPreviewUsesOrderedBasisPoints(t *testing.T) {
	request := account.CreateAccountRequest{
		AccountType: "bank_account", TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "0.0001",
		OwnerIDs: []string{domain.NewMemberID().String(), domain.NewMemberID().String(), domain.NewMemberID().String()},
	}
	shares, err := account.PreviewOwnership(request)
	if err != nil || len(shares) != 3 {
		t.Fatalf("preview = %+v, %v", shares, err)
	}
	for i, bps := range []int{3334, 3333, 3333} {
		if shares[i].MemberID != request.OwnerIDs[i] || shares[i].ShareBPS != bps ||
			shares[i].OpeningAmount == nil || shares[i].OpeningAmount.Amount != []string{"0.00003334", "0.00003333", "0.00003333"}[i] {
			t.Fatalf("unexpected opening split at %d: %+v", i, shares[i])
		}
	}
	request.OwnershipPercentages = []string{"50", "25", "20"}
	_, err = account.PreviewOwnership(request)
	assertNativeAccountError(t, err, "validation", "ownership")
	request.OwnershipPercentages = []string{"50", "25", "25"}
	request.TrackingMode = "holdings"
	shares, err = account.PreviewOwnership(request)
	if err != nil || len(shares) != 3 || shares[0].ShareBPS != 5000 || shares[0].OpeningAmount != nil {
		t.Fatalf("holdings preview = %+v, %v", shares, err)
	}
}

func TestNativeAccountReadsPreserveOwnershipAndArchivedDetails(t *testing.T) {
	ctx := t.Context()
	app := apitest.NewService(t)
	if err := household.NewService(app).CompleteOnboarding(ctx, household.CompleteOnboardingRequest{
		HouseholdName: "Native accounting fixture", BaseCurrency: "USD", MemberNames: []string{"Ada", "Bea"},
		HistoryStartDate: "2000-02-29", Timezone: "Pacific/Kiritimati",
	}); err != nil {
		t.Fatal(err)
	}
	service := account.NewService(app)
	options, err := service.Options(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if options.BaseCurrency != "USD" || options.HistoryStartDate != "2000-02-29" || options.Timezone != "Pacific/Kiritimati" ||
		len(options.Members) != 2 || len(options.Institutions) == 0 || len(options.Groups) == 0 ||
		!slices.Contains(options.Currencies, "JPY") || !slices.Contains(options.AccountTypes, "loan") ||
		len(options.AccountCombinations) != len(domain.LegalAccountCombinations()) ||
		options.DefaultIconsByType["loan"] != "banknote-down" || options.DefaultIconsByType["bank_account"] != "bank" {
		t.Fatalf("native options do not expose the available choices: %+v", options)
	}
	request := account.CreateAccountRequest{
		Name: "Shared", AccountType: "loan", BalanceSheetRole: "liability", TrackingMode: "balance", DefaultCurrency: "USD",
		InstitutionID: &options.Institutions[0].ID, GroupID: &options.Groups[0].ID,
		OpenedOn: &options.HistoryStartDate, IncludeInNetWorth: true, InitialAmount: "99.0123",
		OwnerIDs: []string{options.Members[0].ID, options.Members[1].ID}, OwnershipPercentages: []string{"80.01", "19.99"},
	}
	created, err := service.CreateAccount(ctx, request)
	if err != nil {
		t.Fatal(err)
	}
	activities, err := app.ListActivities(ctx, 10)
	if err != nil || len(activities) != 1 || activities[0].EffectiveLocalDate != "2000-02-29" ||
		wire.FormatTime(activities[0].EffectiveAt) != "2000-02-28T10:00:00.000Z" {
		t.Fatalf("opening activity did not retain its ledger civil date: %+v, %v", activities, err)
	}
	filter := account.AccountFilterRequest{MemberID: &options.Members[1].ID, InstitutionID: request.InstitutionID, GroupID: request.GroupID}
	rows, err := service.ListRows(ctx, filter)
	if err != nil || len(rows) != 1 {
		t.Fatalf("directory filter returned %+v, %v", rows, err)
	}
	row := rows[0]
	if row.Account.ID != created.Account.ID || row.Account.BalanceSheetRole != "liability" ||
		row.DisplayValue == nil || row.DisplayValue.Value == nil || row.DisplayValue.Value.Amount != "99.0123" ||
		row.BaseValue == nil || row.BaseValue.Amount != "99.0123" || !row.Complete || row.InstitutionName == "" || row.GroupName == "" ||
		row.MemberBaseValue == nil || row.MemberBaseValue.Amount != "-19.79255877" || row.MemberBaseValue.Currency != "USD" ||
		!slices.Contains(row.Ownership, wire.OwnershipShareDTO{MemberID: options.Members[0].ID, ShareBPS: 8001}) {
		t.Fatalf("unexpected active liability row: %+v", row)
	}
	if err := service.ArchiveAccount(ctx, created.Account.ID, true); err != nil {
		t.Fatal(err)
	}
	rows, err = service.ListRows(ctx, filter)
	if err != nil || len(rows) != 0 {
		t.Fatalf("active account filter returned archived row: %+v, %v", rows, err)
	}
	filter.IncludeArchived = true
	rows, err = service.ListRows(ctx, filter)
	if err != nil || len(rows) != 1 || rows[0].Account.ArchivedAt == nil || rows[0].DisplayValue != nil || rows[0].BaseValue != nil ||
		rows[0].MemberBaseValue != nil {
		t.Fatalf("unexpected archived row: %+v, %v", rows, err)
	}
	detail, err := service.Detail(ctx, created.Account.ID)
	if err != nil || detail.Valuation != nil || detail.ValuationDate != "" || detail.Record.Account.ID != created.Account.ID || detail.Record.LatestValue == nil ||
		detail.Record.LatestValue.Amount.Amount != "99.0123" || detail.Record.Account.OpenedOn == nil || *detail.Record.Account.OpenedOn != "2000-02-29" {
		t.Fatalf("archived detail lost its exact balance or opening date: %+v, latest value %+v, %v", detail, detail.Record.LatestValue, err)
	}
	if err := service.ArchiveAccount(ctx, created.Account.ID, false); err != nil {
		t.Fatal(err)
	}
	if _, err := service.UpdateAccount(ctx, created.Account.ID, account.UpdateAccountRequest{
		Name: strPtr("Updated loan"), GroupIDSet: true,
	}); err != nil {
		t.Fatal(err)
	}
	app.SetClock(func() time.Time { return time.Date(2026, time.December, 1, 12, 15, 0, 0, time.UTC) })
	detail, err = service.Detail(ctx, created.Account.ID)
	if err != nil || detail.Valuation == nil || detail.ValuationDate != "2026-12-02" || detail.Record.Account.ArchivedAt != nil ||
		detail.Record.Account.Name != "Updated loan" || detail.Record.Account.GroupID != nil ||
		!slices.Equal(detail.Record.Ownership, row.Ownership) {
		t.Fatalf("update or restore lost account state: %+v, %v", detail, err)
	}
	_, err = service.UpdateAccount(ctx, created.Account.ID, account.UpdateAccountRequest{Name: strPtr("")})
	assertNativeAccountError(t, err, "validation", "name")
	request.OpenedOn = strPtr(time.Now().AddDate(1, 0, 0).Format(time.DateOnly))
	_, err = service.CreateAccount(ctx, request)
	assertNativeAccountError(t, err, "validation", "openedOn")
	request.OpenedOn = strPtr("2000-02-28")
	_, err = service.CreateAccount(ctx, request)
	assertNativeAccountError(t, err, "invalid_change_time", "openedOn")
}

func TestNativeAccountDisplayIconInheritsCurrentInstitution(t *testing.T) {
	ctx := t.Context()
	app, members := onboardedApp(t)
	service := account.NewService(app)
	bank, err := app.CreateInstitution(ctx, "Synthetic bank", domain.InstitutionBank, "bank-logo:cmbchina")
	if err != nil {
		t.Fatal(err)
	}
	bankID := bank.ID.String()
	request := account.CreateAccountRequest{
		Name: "Synthetic credit card", AccountType: "credit_card", BalanceSheetRole: "liability",
		TrackingMode: "balance", DefaultCurrency: "USD", InstitutionID: &bankID,
		OwnerIDs: []string{members[0].ID}, InitialAmount: "10",
	}
	created, err := service.CreateAccount(ctx, request)
	if err != nil {
		t.Fatal(err)
	}

	if created.DisplayIconKey != "bank-logo:cmbchina" || created.Account.IconKey != "" {
		t.Fatalf("automatic icon on create = %q (stored %q)", created.DisplayIconKey, created.Account.IconKey)
	}

	check := func(wantDisplay, wantStored string) {
		t.Helper()
		rows, err := service.ListRows(ctx, account.AccountFilterRequest{})
		if err != nil || len(rows) != 1 {
			t.Fatalf("account rows = %+v, %v", rows, err)
		}
		detail, err := service.Detail(ctx, created.Account.ID)
		if err != nil {
			t.Fatal(err)
		}
		if rows[0].DisplayIconKey != wantDisplay || detail.Record.DisplayIconKey != wantDisplay ||
			rows[0].Account.IconKey != wantStored || detail.Record.Account.IconKey != wantStored {
			t.Fatalf("list icon = %q (stored %q), detail icon = %q (stored %q), want %q (stored %q)",
				rows[0].DisplayIconKey, rows[0].Account.IconKey, detail.Record.DisplayIconKey, detail.Record.Account.IconKey, wantDisplay, wantStored)
		}
		if detail.Valuation == nil || detail.Valuation.DisplayIconKey != wantDisplay {
			t.Fatalf("valuation icon did not resolve to %q: %+v", wantDisplay, detail.Valuation)
		}
	}

	check("bank-logo:cmbchina", "")
	if err := app.SetInstitutionIcon(ctx, bank.ID, "bank-logo:bochk"); err != nil {
		t.Fatal(err)
	}
	if err := app.ArchiveInstitution(ctx, bank.ID, true); err != nil {
		t.Fatal(err)
	}
	check("bank-logo:bochk", "")
	if _, err := service.UpdateAccount(ctx, created.Account.ID, account.UpdateAccountRequest{
		IconKey: strPtr("wallet"), IconKeySet: true,
	}); err != nil {
		t.Fatal(err)
	}
	check("wallet", "wallet")
	if _, err := service.UpdateAccount(ctx, created.Account.ID, account.UpdateAccountRequest{
		IconKeySet: true, InstitutionIDSet: true,
	}); err != nil {
		t.Fatal(err)
	}
	check("credit-card", "")
}

func TestNativeAccountShowsCashSleevesAndPartialValuation(t *testing.T) {
	ctx := t.Context()
	app, members := onboardedApp(t)
	service := account.NewService(app)
	created, err := service.CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Travel cash", AccountType: "cash_on_hand", BalanceSheetRole: "asset", TrackingMode: "holdings",
		DefaultCurrency: "USD", OwnerIDs: []string{members[0].ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	id := domain.AccountID(created.Account.ID)
	for currency, amount := range map[string]string{"EUR": "7.1234", "USD": "3.0123"} {
		if _, err := app.AppendAccountCashValue(ctx, id, amount, currency, ""); err != nil {
			t.Fatalf("add %s cash: %v", currency, err)
		}
	}
	detail, err := service.Detail(ctx, id.String())
	if err != nil {
		t.Fatal(err)
	}
	if len(detail.CashBalances) != 2 || detail.CashBalances[0].Amount != (wire.MoneyView{Currency: "EUR", Amount: "7.1234"}) ||
		detail.CashBalances[1].Amount != (wire.MoneyView{Currency: "USD", Amount: "3.0123"}) || detail.CashBalances[0].EffectiveAt == "" ||
		detail.Valuation == nil || detail.Valuation.Complete || detail.Valuation.BaseValue == nil ||
		detail.Valuation.BaseValue.Amount != "3.0123" || detail.Valuation.DisplayValue.MissingCount != 1 {
		t.Fatalf("missing FX erased a known native amount or was counted as zero: %+v", detail)
	}
	if err := service.ArchiveAccount(ctx, id.String(), true); err != nil {
		t.Fatal(err)
	}
	archived, err := service.Detail(ctx, id.String())
	if err != nil || archived.Valuation != nil || !slices.Equal(detail.CashBalances, archived.CashBalances) {
		t.Fatalf("archived account lost its native cash facts: %+v, %v", archived, err)
	}
	_, err = service.Detail(ctx, domain.NewAccountID().String())
	assertNativeAccountError(t, err, "not_found", "")
}

func assertNativeAccountError(t *testing.T, err error, code, field string) {
	t.Helper()
	var problem *apierror.WireError
	if !errors.As(err, &problem) || problem.Code != code || problem.Field != field {
		t.Fatalf("got %v, want %s for field %s", err, code, field)
	}
}
