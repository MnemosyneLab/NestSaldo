package instrument_test

import (
	"context"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/instrument"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
)

func onboardedService(t *testing.T) *instrument.Service {
	t.Helper()
	app := apitest.NewService(t)
	if err := household.NewService(app).CompleteOnboarding(context.Background(), household.CompleteOnboardingRequest{
		HouseholdName: "H", BaseCurrency: "USD", MemberNames: []string{"Alice"},
	}); err != nil {
		t.Fatalf("CompleteOnboarding: %v", err)
	}
	return instrument.NewService(app)
}

func TestCreateAndListInstrument(t *testing.T) {
	service := onboardedService(t)
	ctx := context.Background()
	created, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{
		Name: "NVIDIA", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual",
	})
	if err != nil {
		t.Fatalf("CreateInstrument: %v", err)
	}
	if created.Name != "NVIDIA" || created.QuoteSource != "manual" {
		t.Fatalf("created = %+v", created)
	}
	list, err := service.ListInstruments(ctx, false)
	if err != nil {
		t.Fatalf("ListInstruments: %v", err)
	}
	if len(list) != 1 || list[0].ID != created.ID {
		t.Fatalf("list = %+v, want one instrument matching created", list)
	}
}

func TestInstrumentArtworkRespectsStoredIconsAndAutomaticSelection(t *testing.T) {
	service := onboardedService(t)
	ctx := t.Context()
	automatic, oldStock, logo := "", "stock", "crypto-logo:btc"
	for _, tc := range []struct {
		name, kind, displayKey string
		key                    *string
		wantAutomatic          bool
	}{
		{"Automatic", "stock", "stock", &automatic, true},
		{"Explicit old default", "stock", "stock", &oldStock, false},
		{"Legacy omission", "stock", "stock", nil, false},
		{"Explicit logo", "crypto", logo, &logo, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			created, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{
				Name: tc.name, Type: tc.kind, QuoteCurrency: "USD", IconKey: tc.key,
			})
			if err != nil || created.IconKey != tc.displayKey || created.UsesTypeIcon != tc.wantAutomatic {
				t.Fatalf("create: %+v, %v", created, err)
			}
			edited, err := service.UpdateInstrument(ctx, created.ID, instrument.InstrumentRequest{Name: tc.name + " edited"})
			if err != nil || edited.IconKey != tc.displayKey || edited.UsesTypeIcon != tc.wantAutomatic {
				t.Fatalf("name-only edit: %+v, %v", edited, err)
			}
			list, err := service.ListInstruments(ctx, false)
			if err != nil {
				t.Fatal(err)
			}
			for _, item := range list {
				if item.ID == created.ID {
					if item.IconKey != tc.displayKey || item.UsesTypeIcon != tc.wantAutomatic {
						t.Fatalf("readback: %+v", item)
					}
					return
				}
			}
			t.Fatal("created instrument is missing on readback")
		})
	}
}

func TestCreateInstrumentRequiresProviderBindingWhenSourceIsProvider(t *testing.T) {
	service := onboardedService(t)
	_, err := service.CreateInstrument(context.Background(), instrument.InstrumentRequest{
		Name: "NVIDIA", Type: "stock", QuoteCurrency: "USD", QuoteSource: "provider",
	})
	if err == nil {
		t.Fatal("want a validation error when provider source lacks a provider key/symbol")
	}
	wireErr, ok := apierror.Parse(err.Error())
	if !ok || wireErr.Code != "validation" {
		t.Fatalf("err = %v, want validation code", err)
	}
}

func TestUpdateInstrumentPartialMerge(t *testing.T) {
	service := onboardedService(t)
	ctx := context.Background()
	created, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{
		Name: "NVIDIA", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual",
	})
	if err != nil {
		t.Fatalf("CreateInstrument: %v", err)
	}
	symbol := "NVDA"
	updated, err := service.UpdateInstrument(ctx, created.ID, instrument.InstrumentRequest{
		Name: "NVIDIA Corp", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual", Symbol: &symbol,
	})
	if err != nil {
		t.Fatalf("UpdateInstrument: %v", err)
	}
	if updated.Name != "NVIDIA Corp" || updated.Symbol == nil || *updated.Symbol != "NVDA" {
		t.Fatalf("updated = %+v", updated)
	}
}

func TestArchiveInstrument(t *testing.T) {
	service := onboardedService(t)
	ctx := context.Background()
	created, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{
		Name: "NVIDIA", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual",
	})
	if err != nil {
		t.Fatalf("CreateInstrument: %v", err)
	}
	if err := service.ArchiveInstrument(ctx, created.ID, true); err != nil {
		t.Fatalf("ArchiveInstrument: %v", err)
	}
	active, err := service.ListInstruments(ctx, false)
	if err != nil {
		t.Fatalf("ListInstruments: %v", err)
	}
	if len(active) != 0 {
		t.Fatalf("active = %+v, want empty after archive", active)
	}
}

func TestUpdateInstrumentQuoteSourceInvalid(t *testing.T) {
	service := onboardedService(t)
	ctx := context.Background()
	created, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{
		Name: "NVIDIA", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual",
	})
	if err != nil {
		t.Fatalf("CreateInstrument: %v", err)
	}
	_, err = service.UpdateInstrument(ctx, created.ID, instrument.InstrumentRequest{QuoteSource: "not-a-source"})
	if err == nil {
		t.Fatal("want a validation error for an unsupported quote source")
	}
}

func TestInstrumentDTORoundTripsAsJSON(t *testing.T) {
	service := onboardedService(t)
	created, err := service.CreateInstrument(context.Background(), instrument.InstrumentRequest{
		Name: "NVIDIA", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual",
	})
	if err != nil {
		t.Fatalf("CreateInstrument: %v", err)
	}
	encoded, err := jsoncodec.Marshal(created)
	if err != nil {
		t.Fatalf("jsoncodec.Marshal: %v", err)
	}
	var decoded map[string]any
	if err := jsoncodec.Unmarshal(encoded, &decoded); err != nil {
		t.Fatalf("jsoncodec.Unmarshal: %v", err)
	}
	if len(decoded) == 0 {
		t.Fatal("round-trip produced an empty object")
	}
}

func TestOptionalShortNameWirePatchClearAndDefault(t *testing.T) {
	service := onboardedService(t)
	ctx := context.Background()
	symbol := "000001"
	alias := " 家庭 🌿 "
	i, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{Name: "Fund class A", Symbol: &symbol, Type: "mutual_fund", QuoteCurrency: "USD"})
	if err != nil {
		t.Fatal(err)
	}
	if i.ShortName != "" {
		t.Fatal("new record has nonempty alias")
	}
	updated, err := service.UpdateInstrument(ctx, i.ID, instrument.InstrumentRequest{ShortName: &alias})
	if err != nil || updated.ShortName != "家庭 🌿" {
		t.Fatalf("update %+v %v", updated, err)
	}
	retained, err := service.UpdateInstrument(ctx, i.ID, instrument.InstrumentRequest{Name: i.Name})
	if err != nil || retained.ShortName != updated.ShortName {
		t.Fatalf("omit %+v %v", retained, err)
	}
	empty := " "
	cleared, err := service.UpdateInstrument(ctx, i.ID, instrument.InstrumentRequest{ShortName: &empty})
	if err != nil || cleared.ShortName != "" || cleared.ID != i.ID || cleared.Name != i.Name || cleared.Symbol == nil || *cleared.Symbol != symbol {
		t.Fatalf("clear %+v %v", cleared, err)
	}
}

func TestOldReplaceRequestWithoutShortNamePreservesAlias(t *testing.T) {
	service := onboardedService(t)
	ctx := context.Background()
	alias := "Alias"
	i, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{Name: "Full name", ShortName: &alias, Type: "etf", QuoteCurrency: "USD"})
	if err != nil {
		t.Fatal(err)
	}
	updated, err := service.UpdateInstrument(ctx, i.ID, instrument.InstrumentRequest{Replace: true, Name: "New full name", Type: i.Type, QuoteCurrency: i.QuoteCurrency})
	if err != nil || updated.ShortName != alias {
		t.Fatalf("old complete-form request %+v %v", updated, err)
	}
}

func TestDuplicateAliasesRetainShareClassAndArchivedIdentity(t *testing.T) {
	service := onboardedService(t)
	ctx := context.Background()
	alias := "Family fund"
	firstCode, secondCode := "000001", "000002"
	first, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{Name: "Fund class A", ShortName: &alias, Symbol: &firstCode, Type: "mutual_fund", QuoteCurrency: "USD"})
	if err != nil {
		t.Fatal(err)
	}
	second, err := service.CreateInstrument(ctx, instrument.InstrumentRequest{Name: "Fund class B", ShortName: &alias, Symbol: &secondCode, Type: "mutual_fund", QuoteCurrency: "USD"})
	if err != nil {
		t.Fatal(err)
	}
	if first.ID == second.ID {
		t.Fatal("duplicate alias collapsed identities")
	}
	if err := service.ArchiveInstrument(ctx, first.ID, true); err != nil {
		t.Fatal(err)
	}
	active, err := service.ListInstruments(ctx, false)
	if err != nil || len(active) != 1 || active[0].ID != second.ID || active[0].ShortName != alias {
		t.Fatalf("active %+v %v", active, err)
	}
	all, err := service.ListInstruments(ctx, true)
	if err != nil || len(all) != 2 {
		t.Fatalf("all %+v %v", all, err)
	}
	for _, value := range all {
		if value.ShortName != alias || value.Symbol == nil {
			t.Fatalf("identity %+v", value)
		}
	}
}

func TestManagementCatalogKeepsUnheldAndArchivedInstruments(t *testing.T) {
	service := onboardedService(t)
	ctx := t.Context()
	market, provider, symbol := "NASDAQ", "yahoo_finance", "QA"
	request := instrument.InstrumentRequest{
		Name: "Synthetic unheld", Type: "stock", QuoteCurrency: "USD",
		MarketCode: &market, QuoteSource: "provider", ProviderKey: &provider, ProviderSymbol: &symbol,
	}
	item, err := service.CreateInstrument(ctx, request)
	if err != nil {
		t.Fatal(err)
	}
	request.Replace, request.Name, request.QuoteSource = true, "Synthetic edited", "manual"
	if _, err := service.UpdateInstrument(ctx, item.ID, request); err != nil {
		t.Fatal(err)
	}
	for _, archived := range []bool{true, false} {
		if err := service.ArchiveInstrument(ctx, item.ID, archived); err != nil {
			t.Fatal(err)
		}
		catalog, err := service.ManagementCatalog(ctx)
		if err != nil || len(catalog.Instruments) != 1 || catalog.MarketTimezones[market] != "America/New_York" {
			t.Fatalf("catalog %+v: %v", catalog, err)
		}
		got := catalog.Instruments[0]
		if got.ID != item.ID || got.Name != request.Name || got.QuoteSource != "manual" ||
			got.ProviderKey == nil || *got.ProviderKey != provider || (got.ArchivedAt != nil) != archived {
			t.Fatalf("catalog instrument %+v", got)
		}
	}
}
