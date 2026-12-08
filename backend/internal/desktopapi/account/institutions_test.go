package account_test

import (
	"slices"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/directory"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/quote"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

func TestInstitutionGroupsMatchVisibleRowsAndExcludeArchivedValue(t *testing.T) {
	ctx := t.Context()
	app, members := onboardedApp(t)
	service := account.NewService(app)
	directoryService := directory.NewService(app)
	main, err := directoryService.CreateInstitution(ctx, "Synthetic Main Bank", "bank", "")
	if err != nil {
		t.Fatal(err)
	}
	unpriced, err := directoryService.CreateInstitution(ctx, "Synthetic Overseas Bank", "bank", "")
	if err != nil {
		t.Fatal(err)
	}
	create := func(name, kind, role, mode, currency, amount string, institutionID *string) string {
		t.Helper()
		row, err := service.CreateAccount(ctx, account.CreateAccountRequest{
			Name: name, AccountType: kind, BalanceSheetRole: role, TrackingMode: mode, InstitutionID: institutionID,
			DefaultCurrency: currency, InitialAmount: amount, OwnerIDs: []string{members[0].ID},
		})
		if err != nil {
			t.Fatal(err)
		}
		return row.Account.ID
	}
	asset := create("Checking", "bank_account", "asset", "balance", "USD", "10.0003", &main.ID)
	debt := create("Loan", "loan", "liability", "balance", "USD", "13.3334", &main.ID)
	foreign := create("Foreign cash sleeves", "cash_on_hand", "asset", "holdings", "USD", "", &main.ID)
	if _, err := app.AppendAccountCashValue(ctx, domain.AccountID(foreign), "1.0002", "USD", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := app.AppendAccountCashValue(ctx, domain.AccountID(foreign), "2.1111", "EUR", ""); err != nil {
		t.Fatal(err)
	}
	archived := create("Archived savings", "bank_account", "asset", "balance", "USD", "99", &main.ID)
	if err := service.ArchiveAccount(ctx, archived, true); err != nil {
		t.Fatal(err)
	}
	missing := create("Unavailable FX", "bank_account", "asset", "balance", "EUR", "42", &unpriced.ID)
	zero := create("Unassigned wallet", "cash_on_hand", "asset", "balance", "USD", "0", nil)

	result, err := service.GroupedRows(ctx, account.GroupedListRequest{Filter: account.AccountFilterRequest{IncludeArchived: true}})
	if err != nil || len(result.Rows) != 6 || len(result.Groups) != 3 {
		t.Fatalf("grouped read did not contain all visible accounts: %+v, %v", result, err)
	}
	mainGroup, missingGroup, unassigned := result.Groups[0], result.Groups[1], result.Groups[2]
	if mainGroup.InstitutionID == nil || *mainGroup.InstitutionID != main.ID || mainGroup.InstitutionName != main.Name ||
		mainGroup.ActiveCount != 3 || mainGroup.ArchivedCount != 1 || mainGroup.MissingCount != 1 || mainGroup.Total != nil ||
		mainGroup.KnownSubtotal == nil || *mainGroup.KnownSubtotal != (wire.SignedMoneyView{Amount: "-2.3329", Currency: "USD"}) {
		t.Fatalf("group missed the signed or partial values, or counted an archived value: %+v", mainGroup)
	}
	if !slices.Equal(mainGroup.AccountIDs, []string{debt, asset, foreign, archived}) {
		t.Fatalf("group accounts are not ordered by absolute known balance: %+v", mainGroup)
	}
	if missingGroup.InstitutionID == nil || *missingGroup.InstitutionID != unpriced.ID || missingGroup.MissingCount != 1 ||
		missingGroup.Total != nil || missingGroup.KnownSubtotal != nil || !slices.Equal(missingGroup.AccountIDs, []string{missing}) {
		t.Fatalf("missing base value was presented as zero: %+v", missingGroup)
	}
	if unassigned.InstitutionID != nil || !slices.Equal(unassigned.AccountIDs, []string{zero}) || unassigned.Total == nil || unassigned.Total.Amount != "0" {
		t.Fatalf("true zero or unassigned institution was lost: %+v", unassigned)
	}
	filtered, err := service.GroupedRows(ctx, account.GroupedListRequest{VisibleIDs: []string{asset, debt, debt, zero},
		Filter: account.AccountFilterRequest{InstitutionID: &main.ID}})
	if err != nil || len(filtered.Rows) != 2 || len(filtered.Groups) != 1 || len(filtered.Groups[0].AccountIDs) != 2 ||
		filtered.Groups[0].Total == nil || filtered.Groups[0].Total.Amount != "-3.3331" ||
		!slices.Equal(filtered.Groups[0].AccountIDs, []string{debt, asset}) {
		t.Fatalf("combined institution and visible-ID filters produced a mismatched total: %+v, %v", filtered, err)
	}
	debtOnly, err := service.GroupedRows(ctx, account.GroupedListRequest{VisibleIDs: []string{debt}})
	if err != nil || len(debtOnly.Groups) != 1 || debtOnly.Groups[0].Total == nil || debtOnly.Groups[0].Total.Amount != "-13.3334" {
		t.Fatalf("liability-only subtotal did not preserve the negative value: %+v, %v", debtOnly, err)
	}
	archivedOnly, err := service.GroupedRows(ctx, account.GroupedListRequest{VisibleIDs: []string{archived},
		Filter: account.AccountFilterRequest{IncludeArchived: true}})
	if err != nil || len(archivedOnly.Rows) != 1 || len(archivedOnly.Groups) != 1 || archivedOnly.Groups[0].ArchivedCount != 1 ||
		archivedOnly.Groups[0].ActiveCount != 0 || archivedOnly.Groups[0].KnownSubtotal != nil || archivedOnly.Groups[0].Total != nil {
		t.Fatalf("archive-only group gained a current subtotal: %+v, %v", archivedOnly, err)
	}
	var request account.GroupedListRequest
	if err := jsoncodec.Unmarshal([]byte(`{"visibleIds":[]}`), &request); err != nil {
		t.Fatal(err)
	}
	empty, err := service.GroupedRows(ctx, request)
	if err != nil || len(empty.Rows) != 0 || len(empty.Groups) != 0 {
		t.Fatalf("empty search scope selected accounts: %+v, %v", empty, err)
	}
}

func TestInstitutionGroupRoundsAfterAddingExactConvertedValues(t *testing.T) {
	ctx := t.Context()
	app, members := onboardedApp(t)
	service := account.NewService(app)
	for _, item := range []struct{ name, amount string }{{"Tiny euro transfer A", "0.9"}, {"Tiny euro transfer B", "1"}} {
		if _, err := service.CreateAccount(ctx, account.CreateAccountRequest{
			Name: item.name, AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance",
			DefaultCurrency: "EUR", InitialAmount: item.amount, OwnerIDs: []string{members[0].ID},
		}); err != nil {
			t.Fatal(err)
		}
	}
	quotes := quote.NewService(app)
	if _, err := quotes.SetFXPreference(ctx, "EUR", "USD", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := quotes.AppendManualFXQuote(ctx, "EUR", "USD", "0.00006", ""); err != nil {
		t.Fatal(err)
	}
	result, err := service.GroupedRows(ctx, account.GroupedListRequest{})
	if err != nil || len(result.Groups) != 1 || len(result.Rows) != 2 || result.Groups[0].Total == nil {
		t.Fatalf("could not price both accounts: %+v, %v", result, err)
	}
	for _, row := range result.Rows {
		if row.BaseValue == nil || row.BaseValue.Amount != "0.0001" {
			t.Fatalf("unexpected account display amount: %+v", row)
		}
	}
	if result.Groups[0].Total.Amount != "0.0001" {
		t.Fatalf("sum used rounded row amounts: %+v", result.Groups[0].Total)
	}
	if result.Groups[0].AccountIDs[0] != result.Rows[1].Account.ID {
		t.Fatalf("group order used rounded amounts: %+v", result.Groups[0].AccountIDs)
	}
}
