package application

import (
	"reflect"
	"slices"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func reportAllocations(t *testing.T, input AnalysisInputs) []WealthReportAllocation {
	t.Helper()
	var book wealthAllocationBook
	q := analysisBaseQuery(domain.ValuationBase)
	q.To = "2026-08-02"
	balances, err := projectWealthReportBalances(t.Context(), input, q, &book)
	if err != nil {
		t.Fatal(err)
	}
	rows, err := book.project(input, balances)
	if err != nil {
		t.Fatal(err)
	}
	return rows
}

func TestWealthReportAllocationCurrencyAndClassification(t *testing.T) {
	h := domain.NewHouseholdID()
	bank := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	broker := analysisAccount(h, "SGD", domain.TrackingHoldings, domain.RoleAsset)
	broker.AccountType = domain.TypeBrokerage
	id1, id2 := domain.NewInstitutionID(), domain.NewInstitutionID()
	bank.InstitutionID, broker.InstitutionID = &id1, &id2
	card := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleLiability)
	card.AccountType = domain.TypeCreditCard
	input := wealthBalanceFixture(t, bank, broker, card)
	input.Portfolio.Institutions = []domain.Institution{{ID: id1, Name: "Bank"}, {ID: id2, Name: "Bank"}}
	instrument, holding := domain.NewInstrumentID(), domain.NewHoldingID()
	input.Portfolio.Instruments = []domain.Instrument{{ID: instrument, Type: domain.InstrumentStock, QuoteCurrency: "USD"}}
	stock := wealthItem(broker, "USD", "10", "70")
	stock.HoldingID, stock.InstrumentID = &holding, &instrument
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(bank, "CNY", "50", "50"), wealthItem(card, "CNY", "90", "90"), wealthItem(broker, "SGD", "10", "50")),
		wealthClose("2026-08-02", wealthItem(bank, "CNY", "70", "70"), wealthItem(card, "CNY", "-10", "-10"), wealthItem(broker, "SGD", "10", "50"), stock),
	}
	rows := reportAllocations(t, input)
	if len(rows) != 4 || !rows[0].Household || rows[1].Household || rows[1].Currency != "CNY" || rows[1].Closing.Amount != "80" || len(rows[1].Currencies) != 0 {
		t.Fatal("household and native scopes mixed", rows)
	}
	main := rows[0]
	requireWealthAmount(t, main.Opening, "CNY", "100", "ok", false)
	requireWealthAmount(t, main.Closing, "CNY", "200", "ok", false)
	if len(main.Classes) != 3 || main.Classes[0].Key != "cash" || main.Classes[0].Closing.Amount != "120" || *main.Classes[0].OpeningShare != "1" || *main.Classes[0].ClosingShare != "0.6" || *main.Classes[0].ShareChange != "-0.4" || main.Classes[0].Change.Amount != "20" ||
		main.Classes[1].Key != "stock" || *main.Classes[1].OpeningShare != "0" || main.Classes[2].Key != domain.BucketCreditCard || main.Classes[2].Opening.Amount != "0" {
		t.Fatal("cash, holdings or card overpayment misclassified", main.Classes)
	}
	if len(main.Institutions) != 3 || main.Institutions[0].Key != id2.String() || main.Institutions[0].Name != "Bank" || main.Institutions[1].Key != id1.String() || main.Institutions[2].Key != "" {
		t.Fatal("institution identities merged", main.Institutions)
	}
	if len(main.Currencies) != 3 || main.Currencies[0].Key != "CNY" || main.Currencies[1].Key != "USD" || main.Currencies[1].Closing.Amount != "70" || *main.Currencies[2].ShareChange != "-0.25" ||
		rows[3].Classes[0].Closing.Amount != "10" || rows[3].Classes[0].OpeningShare != nil || *rows[3].Classes[0].ClosingShare != "1" {
		t.Fatal("currency weights or zero denominator", rows)
	}
	slices.Reverse(input.Snapshots[1].Items)
	slices.Reverse(input.Portfolio.Institutions)
	if next := reportAllocations(t, input); !reflect.DeepEqual(rows, next) {
		t.Fatal("source order affects published allocation")
	}
	input.Snapshots[1].Items[0].BaseAmountExact = "65"
	if next := reportAllocations(t, input); next[0].Closing.Amount != "195" || !reflect.DeepEqual(rows[1:], next[1:]) {
		t.Fatal("pure FX edit leaked into a native allocation")
	}
}

func TestWealthReportAllocationGaps(t *testing.T) {
	h := domain.NewHouseholdID()
	bank := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	foreign := analysisAccount(h, "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, bank, foreign)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(bank, "CNY", "50", "50"), wealthItem(foreign, "SGD", "10", "")),
		wealthClose("2026-08-02", wealthItem(bank, "CNY", "55", "55"), wealthItem(foreign, "SGD", "11", "55")),
	}
	rows := reportAllocations(t, input)
	requireWealthAmount(t, rows[0].Opening, "CNY", "50", "partial", false)
	class := rows[0].Classes[0]
	if class.OpeningShare != nil || class.ShareChange != nil || class.Change != nil || *class.ClosingShare != "1" || *rows[2].Classes[0].OpeningShare != "1" || rows[2].Classes[0].Change.Amount != "1" {
		t.Fatal("missing FX must suppress household percentages only", rows)
	}
	first := &input.Snapshots[0].Items[1]
	first.NativeAmount = ""
	if native := reportAllocations(t, input)[2].Classes[0]; native.Opening.Amount != "" || native.OpeningShare != nil || native.Change != nil {
		t.Fatal("unknown native holding treated as zero", native)
	}
	*first = wealthItem(foreign, "SGD", "10", "50")
	first.FXQuoteID = new(domain.NewFXQuoteID().String())
	rows = reportAllocations(t, input)
	if !rows[0].Opening.Estimated || rows[0].Classes[0].OpeningShare != nil || rows[0].Classes[0].Change != nil || rows[2].Classes[0].OpeningShare == nil {
		t.Fatal("provisional FX used as confirmed", rows)
	}
	input.Snapshots = input.Snapshots[1:]
	for _, row := range reportAllocations(t, input) {
		requireWealthAmount(t, row.Opening, row.Currency, "", "unavailable", false)
		if row.Classes[0].Opening.Amount != "" || row.Classes[0].Change != nil || row.Institutions[0].OpeningShare != nil {
			t.Fatal("missing inventory invented an opening", row)
		}
	}
}

func TestWealthReportAllocationUnknownCardBalance(t *testing.T) {
	h := domain.NewHouseholdID()
	bank := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	card := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleLiability)
	card.AccountType = domain.TypeCreditCard
	input := wealthBalanceFixture(t, bank, card)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(bank, "CNY", "150", "150"), wealthItem(card, "CNY", "", "")),
		wealthClose("2026-08-02", wealthItem(bank, "CNY", "150", "150"), wealthItem(card, "CNY", "40", "40")),
	}
	for _, scope := range reportAllocations(t, input) {
		requireWealthAmount(t, scope.Opening, "CNY", "150", "partial", false)
		if len(scope.Classes) != 2 || scope.Classes[0].OpeningShare != nil ||
			scope.Classes[0].ShareChange != nil || *scope.Classes[0].ClosingShare != "1" {
			t.Fatal("unverified credit included in the denominator", scope)
		}
	}
}

func TestWealthReportAllocationPositiveAssetsAndRounding(t *testing.T) {
	h := domain.NewHouseholdID()
	a := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	b := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	c := analysisAccount(h, "CNY", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, a, b, c)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(a, "CNY", "1.00004", "1.00004"), wealthItem(c, "CNY", "-4", "-4")),
		wealthClose("2026-08-02", wealthItem(a, "CNY", "1.00003", "1.00003"), wealthItem(b, "CNY", "0.00003", "0.00003")),
	}
	for _, scope := range reportAllocations(t, input) {
		row := scope.Classes[0]
		if row.Opening.Amount != "1" || row.Closing.Amount != "1.0001" || row.Change.Amount != "0.0001" || *row.OpeningShare != "1" || *row.ShareChange != "0" {
			t.Fatal("nonpositive balance included or rounded too soon", row)
		}
	}
}
