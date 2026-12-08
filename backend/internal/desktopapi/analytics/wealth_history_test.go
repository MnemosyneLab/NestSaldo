package analytics

import (
	"slices"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthHistoryOrdersByTheDisplayedDate(t *testing.T) {
	amount := func(value string) *application.HistoricalOverviewCell {
		return &application.HistoricalOverviewCell{
			BaseAmount:       &value,
			DisplayValuation: domain.ValuationAmount{Total: &domain.MoneyView{Amount: value}},
		}
	}
	known := &application.HistoricalOverviewCell{
		DisplayValuation: domain.ValuationAmount{KnownSubtotal: &domain.MoneyView{Amount: "10"}},
	}
	first := "3"
	second := "25"
	zero := "0"
	for _, test := range []struct {
		name       string
		comparison *application.HistoricalOverviewState
		rows       []string
	}{
		{"single date", nil, []string{"a", "a1", "a2", "b", "closed", "debt", "partial"}},
		{"right date", &application.HistoricalOverviewState{}, []string{"b", "partial", "a", "a2", "a1", "debt", "closed"}},
	} {
		t.Run(test.name, func(t *testing.T) {
			overview := application.HistoricalOverviewResult{
				Right: test.comparison,
				Left: application.HistoricalOverviewState{
					ByClass:    []application.HistoricalOverviewAllocation{{Key: "cash", Amount: first}, {Key: "stock", Amount: second}},
					ByCurrency: []application.HistoricalOverviewAllocation{{Key: "CNY", Amount: zero}, {Key: "USD", Amount: first}},
				},
				Rows: []application.HistoricalOverviewRow{
					{Key: "a", Left: amount("100"), Right: amount("5")},
					{Key: "a1", ParentKey: "a", Left: amount("75"), Right: amount("1")},
					{Key: "a2", ParentKey: "a", Left: amount("25"), Right: amount("4")},
					{Key: "b", Left: amount("20"), Right: amount("20")},
					{Key: "closed", Left: amount("18")},
					{Key: "debt", Role: "liability", Left: amount("1000"), Right: amount("1000")},
					{Key: "partial", Right: known},
				},
				Categories: []application.HistoricalCategoryComparison{
					{Role: "asset", Dimension: "byClass", Key: "absent", Left: application.HistoricalCategoryCell{Amount: &second}},
					{Role: "asset", Dimension: "byClass", Key: "cash", Right: application.HistoricalCategoryCell{Amount: &zero}},
					{Role: "asset", Dimension: "byClass", Key: "stock", Right: application.HistoricalCategoryCell{KnownAmount: &first}},
					{Role: "asset", Dimension: "byCurrency", Key: "CNY", Right: application.HistoricalCategoryCell{Amount: &zero}},
					{Role: "asset", Dimension: "byCurrency", Key: "USD", Right: application.HistoricalCategoryCell{Amount: &second}},
				},
			}
			orderWealthHistoryLists(&overview)
			keys := make([]string, 0, len(overview.Rows))
			for _, row := range overview.Rows {
				keys = append(keys, row.Key)
			}
			if !slices.Equal(keys, test.rows) {
				t.Fatalf("unexpected account order: %v", keys)
			}
			if test.comparison == nil {
				if overview.Left.ByClass[0].Key != "stock" || overview.Left.ByCurrency[0].Key != "USD" {
					t.Fatalf("single-date allocations did not descend by amount: %+v", overview.Left)
				}
			} else {
				keys = keys[:0]
				for _, category := range overview.Categories {
					keys = append(keys, category.Key)
				}
				if !slices.Equal(keys, []string{"stock", "cash", "absent", "USD", "CNY"}) {
					t.Fatalf("unexpected comparison allocation order: %v", keys)
				}
			}
		})
	}
}
