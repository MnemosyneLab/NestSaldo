package application

import (
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthConcentrationSeparatesDatesAndUnpricedLeaves(t *testing.T) {
	t.Parallel()
	cell := func(class string, value *string) *HistoricalOverviewCell {
		return &HistoricalOverviewCell{AssetClass: class, BaseAmount: value, Included: true, Complete: value != nil,
			DisplayValuation: domain.ValuationAmount{Quality: domain.ValuationQuality{Coverage: domain.CoverageVerified}}}
	}
	previous := []HistoricalOverviewRow{
		{Key: "a", AccountID: "a", Kind: "account", Name: "Broker", Role: "asset", Left: cell("", strPtr("32"))},
		{Key: "cash", ParentKey: "a", AccountID: "a", Kind: "cash", Role: "asset", Left: cell("cash", strPtr("12"))},
		{Key: "stock-a", ParentKey: "a", AccountID: "a", InstrumentID: "stock", Kind: "holding", Role: "asset", Left: cell("stock", strPtr("20"))},
		{Key: "stock-b", ParentKey: "b", AccountID: "b", InstrumentID: "stock", Kind: "holding", Role: "asset", Left: cell("stock", strPtr("8"))},
		{Key: "deposit", ParentKey: "b", AccountID: "b", InstrumentID: "term", Kind: "holding", Role: "asset", Left: cell("bank_investment_product", strPtr("10"))},
		{Key: "fx-gap", ParentKey: "b", AccountID: "b", Kind: "cash", Role: "asset", Left: cell("cash", nil)},
		{Key: "zero", ParentKey: "b", AccountID: "b", Kind: "cash", Role: "asset", Left: cell("cash", strPtr("0"))},
		{Key: "negative", ParentKey: "b", AccountID: "b", Kind: "cash", Role: "asset", Left: cell("cash", strPtr("-7"))},
		{Key: "debt", ParentKey: "c", AccountID: "c", Kind: "balance", Role: "liability", Left: cell("loan", strPtr("100"))},
	}
	later := []HistoricalOverviewRow{
		{Key: "cash", ParentKey: "a", AccountID: "a", Kind: "cash", Role: "asset", Left: cell("cash", strPtr("55"))},
		{Key: "stock-a", ParentKey: "a", AccountID: "a", InstrumentID: "stock", Kind: "holding", Role: "asset", Left: cell("stock", strPtr("1"))},
		{Key: "new-cash", ParentKey: "b", AccountID: "b", Kind: "cash", Role: "asset", Left: cell("cash", strPtr("9"))},
	}
	first, err := projectWealthConcentration(alignHistoricalOverview(previous, later, true))
	if err != nil {
		t.Fatal(err)
	}
	if first.Positive != "50" || first.Negative != "-7" || first.MissingCount != 1 || first.ZeroCount != 1 || len(first.Leaves) != 7 || len(first.Classes) != 3 {
		t.Fatalf("bad eligible-leaf denominator or coverage: %+v", first)
	}
	stock := first.Assets[0]
	if stock.ID != "instrument:stock" || stock.Amount != "28" || stock.Ratio != "0.56" || len(stock.LeafIDs) != 2 {
		t.Fatalf("stock did not aggregate with drillable holdings: %+v", stock)
	}
	second, err := projectWealthConcentration(later)
	if err != nil || second.Positive != "65" || second.MissingCount != 0 || len(second.Leaves) != 3 {
		t.Fatalf("later date did not use its own leaves: %+v, %v", second, err)
	}
	empty, err := projectWealthConcentration([]HistoricalOverviewRow{})
	if err != nil || empty.Positive != "0" || len(empty.Assets) != 0 {
		t.Fatalf("empty history: %+v, %v", empty, err)
	}
}
