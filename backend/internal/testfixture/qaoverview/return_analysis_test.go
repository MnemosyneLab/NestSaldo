package qaoverview

import (
	"path/filepath"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analysis"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

func TestNativeReturnReference(t *testing.T) {
	// This instant falls on December 2 in Pacific/Kiritimati.
	now := time.Date(2026, 12, 1, 18, 20, 0, 0, time.UTC)
	open := func(t *testing.T, scenario string) (Evidence, *analysis.Service) {
		t.Helper()
		evidence, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), scenario, now)
		if err != nil {
			t.Fatal(err)
		}
		db, err := sqlite.Open(evidence.Database)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() {
			if err := db.Close(); err != nil {
				t.Error(err)
			}
		})
		app := testfixture.NewService(testfixture.Repository(db))
		testfixture.SetClock(app, func() time.Time { return now })
		return evidence, analysis.NewService(app)
	}
	isMoney := func(amount *wire.SignedMoneyView, value, currency string) bool {
		return amount != nil && amount.Amount == value && amount.Currency == currency
	}

	t.Run("complete ledger and external contribution", func(t *testing.T) {
		evidence, service := open(t, "asset-changes-balanced")
		query := analysis.AnalysisQueryRequest{From: evidence.AssetChanges.From, To: evidence.AssetChanges.To, IncludeCash: true}
		result, err := service.ReturnCalendar(t.Context(), query, query.To[:7], "day")
		if err != nil {
			t.Fatal(err)
		}
		value := result.Summary
		const linked = "0.2328767123287671161670583290346"
		if !result.Available || result.Status != "ok" || value.AmountStatus != "complete" ||
			!isMoney(value.BeginningInvestedValue, "200", "CNY") || !isMoney(value.EndingInvestedValue, "270", "CNY") ||
			!isMoney(value.ReturnAmount, "51", "CNY") || value.ReturnRate == nil || *value.ReturnRate != linked ||
			value.RatedDays != 4 || value.TotalDays != 4 {
			t.Fatalf("return with external CNY 20 contribution: %+v", value)
		}
		if len(result.Cells) != 4 || !isMoney(result.Cells[0].ReturnAmount, "0", "CNY") ||
			result.Cells[0].ReturnRate == nil || *result.Cells[0].ReturnRate != "0" {
			t.Fatalf("cash deposit counted as return: %+v", result.Cells)
		}

		withoutInflow := query
		withoutInflow.From = "2026-11-28"
		trend, err := service.ReturnTrend(t.Context(), withoutInflow, "cumulative_amount")
		if err != nil {
			t.Fatal(err)
		}
		if len(trend.Points) != 3 || !isMoney(trend.Amount, "51", "CNY") || trend.Rate == nil || *trend.Rate != linked ||
			!isMoney(trend.Points[1].Value, "20", "CNY") || !isMoney(trend.Points[2].Value, "51", "CNY") {
			t.Fatalf("return after the external contribution: %+v", trend)
		}
		parts, err := service.Contribution(t.Context(), query, "total_return", "instrument", "amount_desc")
		if err != nil {
			t.Fatal(err)
		}
		if len(parts.Rows) != 3 || !isMoney(parts.Summary.Total, "51", "CNY") ||
			parts.Rows[0].Key != evidence.AssetChanges.InstrumentID.String() ||
			!isMoney(parts.Rows[0].Amount, "44", "CNY") || !isMoney(parts.Rows[1].Amount, "10", "CNY") ||
			!isMoney(parts.Rows[2].Amount, "-3", "CNY") {
			t.Fatalf("contribution groups differ from reference: %+v", parts)
		}
		zero := evidence.AssetChanges.ZeroDate
		query = analysis.AnalysisQueryRequest{From: zero, To: zero, ScopeKind: "account", ScopeID: evidence.AssetChanges.USDAccountID.String(), Valuation: "native", IncludeCash: true}
		day, err := service.ReturnDay(t.Context(), query, zero)
		if err != nil {
			t.Fatal(err)
		}
		if day.Available || day.ReturnAmount != nil || day.ReturnRate != nil || day.RatedDays != 0 || day.TotalDays != 1 || len(day.Contributors) != 0 {
			t.Fatalf("zero-only account should have no return: %+v", day)
		}
	})

	t.Run("missing instrument price and FX", func(t *testing.T) {
		_, service := open(t, "partial")
		query := analysis.AnalysisQueryRequest{From: "2026-11-29", To: "2026-11-30", IncludeCash: true}
		result, err := service.ReturnTrend(t.Context(), query, "linked_rate")
		if err != nil {
			t.Fatal(err)
		}
		if result.Status != "partial" || result.Rate == nil || !isMoney(result.Amount, "3", "CNY") ||
			result.RatedDays != 1 || result.TotalDays != 2 || result.MissingValuationDays != 1 ||
			len(result.Points) != 2 || result.Points[0].Rate == nil || *result.Rate != *result.Points[0].Rate ||
			result.Points[1].Rate != nil || !result.Points[1].ValuationMissing {
			t.Fatalf("partial return should retain the supported day's rate and the later valuation gap: %+v", result)
		}
	})

	t.Run("activity on either side of book midnight", func(t *testing.T) {
		_, service := open(t, "wealth-boundary")
		query := analysis.AnalysisQueryRequest{From: "2026-11-29", To: "2026-11-30", IncludeCash: true}
		result, err := service.ReturnCalendar(t.Context(), query, "2026-11", "day")
		if err != nil {
			t.Fatal(err)
		}
		if len(result.Cells) != 2 || result.Cells[0].Date != "2026-11-29" || result.Cells[1].Date != "2026-11-30" ||
			!isMoney(result.Cells[0].EndingInvestedValue, "12.3456", "CNY") ||
			!isMoney(result.Cells[1].EndingInvestedValue, "12.3457", "CNY") ||
			!isMoney(result.Summary.ReturnAmount, "0", "CNY") {
			t.Fatalf("two UTC same-day contributions must affect different local closes: %+v", result)
		}
	})
}
