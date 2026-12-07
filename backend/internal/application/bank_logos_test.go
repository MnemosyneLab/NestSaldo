package application

import (
	"path/filepath"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture/repos"
)

func TestBankIconsSurviveEditsAndSnapshotReopen(t *testing.T) {
	t.Parallel()
	s, ctx, b, _ := newOnboardedService(t, "bank-icons", []string{"Owner"})
	institution, err := s.CreateInstitution(ctx, "Test bank", domain.InstitutionBank)
	if err != nil {
		t.Fatal(err)
	}
	if err = s.SetInstitutionIcon(ctx, institution.ID, "bank-logo:icbc"); err != nil {
		t.Fatal(err)
	}
	ids := map[string]domain.AccountID{}
	for _, key := range []string{"", "wallet", "bank-logo:boc", "bank-logo:bochk", "bank-logo:standard-chartered", "fund", "bond", "term-deposit", "lending", "land", "commercial-property", "collectible", "digital-asset", "crypto-logo:btc", "crypto-logo:eth", "crypto-logo:sol", "crypto-logo:usdc"} {
		a, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Test " + key, AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "0", InstitutionID: institution.ID.String(), IconKey: key, OwnerIDs: []domain.MemberID{b.Members[0].ID}})
		if err != nil {
			t.Fatal(err)
		}
		ids[key] = a.Account.ID
	}
	assertIcons := func(service *Service) {
		t.Helper()
		for key, id := range ids {
			a, err := service.accountRecord(ctx, id)
			if err != nil {
				t.Fatal(err)
			}
			got := ""
			if a.Account.IconKey != nil {
				got = *a.Account.IconKey
			}
			if got != key {
				t.Fatalf("stored icon = %q, want %q", got, key)
			}
		}
		institutions, err := service.ListInstitutions(ctx, true)
		if err != nil {
			t.Fatal(err)
		}
		found := false
		for _, item := range institutions {
			if item.ID == institution.ID {
				found = item.IconKey != nil && *item.IconKey == "bank-logo:abchina"
			}
		}
		if !found {
			t.Fatal("institution logo did not persist")
		}
	}
	if err := s.SetInstitutionIcon(ctx, institution.ID, "bank-logo:abchina"); err != nil {
		t.Fatal(err)
	}
	for _, id := range ids {
		if _, err := s.fixtureUpdateAccount(ctx, id, AccountInput{Name: "Renamed"}); err != nil {
			t.Fatal(err)
		}
	}
	assertIcons(s)
	// A logo override can be reset to the existing empty sentinel and saved again.
	id := ids[""]
	if _, err := s.fixtureUpdateAccount(ctx, id, AccountInput{IconKey: "bank-logo:boc", IconKeySet: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureUpdateAccount(ctx, id, AccountInput{IconKeySet: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureUpdateAccount(ctx, id, AccountInput{Name: "Inherited"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureUpdateAccount(ctx, id, AccountInput{IconKey: "bank-logo:unknown", IconKeySet: true}); err == nil {
		t.Fatal("unknown logo accepted")
	}
	assertIcons(s)
	// Use the same verified SQLite snapshot format consumed by backup restore.
	path := filepath.Join(t.TempDir(), "icons.db")
	if err := s.SnapshotTo(ctx, path); err != nil {
		t.Fatal(err)
	}
	verified, err := sqlite.OpenReadOnlyForVerify(path)
	if err != nil {
		t.Fatal(err)
	}
	verified.Close()
	db, err := sqlite.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	assertIcons(NewService(repos.New(db)))
}

func TestInstitutionLogosSurviveCreateEditAndReopen(t *testing.T) {
	t.Parallel()
	service, ctx, _, _ := newOnboardedService(t, "institution-icons", nil)
	expected := map[domain.InstitutionID]string{}
	for _, entry := range []struct {
		name, key string
		kind      domain.InstitutionType
	}{
		{"Synthetic broker", "institution-logo:moomoo", domain.InstitutionBrokerage},
		{"Synthetic payments", "institution-logo:wechat-pay", domain.InstitutionOther},
		{"Synthetic benefits", "institution-logo:housing-provident-fund", domain.InstitutionGovernment},
		{"Synthetic legacy bank", "bank-logo:boc", domain.InstitutionBank},
		{"Synthetic custom icon", "wallet", domain.InstitutionOther},
		{"Synthetic automatic icon", "", domain.InstitutionOther},
	} {
		institution, err := service.CreateInstitution(ctx, entry.name, entry.kind, entry.key)
		if err != nil {
			t.Fatalf("create %s: %v", entry.name, err)
		}
		expected[institution.ID] = entry.key
		name := institution.Name + " revised"
		edit := DirectoryEdit{Name: &name}
		if entry.key == "institution-logo:wechat-pay" {
			newIcon := "institution-logo:quickpass"
			edit.IconKey = &newIcon
			expected[institution.ID] = newIcon
		}
		if _, err := service.EditInstitution(ctx, institution.ID, edit); err != nil {
			t.Fatalf("edit %s: %v", entry.name, err)
		}
	}

	snapshot := filepath.Join(t.TempDir(), "institution-icons.db")
	if err := service.SnapshotTo(ctx, snapshot); err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.Open(snapshot)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	institutions, err := NewService(repos.New(db)).ListInstitutions(ctx, true)
	if err != nil {
		t.Fatal(err)
	}
	for _, institution := range institutions {
		want, tracked := expected[institution.ID]
		if !tracked {
			continue
		}
		delete(expected, institution.ID)
		if want == "" {
			if institution.IconKey != nil || institution.AutomaticIconType() != domain.InstitutionOther {
				t.Errorf("automatic icon changed on reopen: %+v", institution)
			}
		} else if institution.IconKey == nil || *institution.IconKey != want || institution.AutomaticIconType() != "" {
			t.Errorf("%s: stored icon = %q, want %q", institution.Name, institution.DisplayIconKey(), want)
		}
	}
	if len(expected) != 0 {
		t.Fatalf("institutions missing after reopen: %v", expected)
	}
}
