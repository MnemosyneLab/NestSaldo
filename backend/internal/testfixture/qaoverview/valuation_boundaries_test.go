package qaoverview

import (
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analysis"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analytics"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

func TestNativePartialValuationBoundaries(t *testing.T) {
	ctx := t.Context()
	now := time.Date(2026, 12, 1, 18, 20, 0, 0, time.UTC)
	evidence, err := Seed(ctx, filepath.Join(t.TempDir(), "ledger"), "partial", now)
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
	repo := testfixture.Repository(db)
	app := testfixture.NewService(repo)
	testfixture.SetClock(app, func() time.Time { return now })
	assets := analysis.NewService(app)
	history := analytics.NewService(app)
	const lastComplete, lastPartial, recovered = "2026-11-29", "2026-11-30", "2026-12-01"
	catalog, err := assets.AssetChangesContext(ctx)
	if err != nil {
		t.Fatal(err)
	}
	var unpricedID string
	for _, instrument := range catalog.Instruments {
		if instrument.FullName == "Synthetic equity without a quote" {
			unpricedID = instrument.ID
		}
	}
	t.Run("wealth rows and chart preserve the difference between zero and unavailable", func(t *testing.T) {
		var zeroID string
		for _, account := range catalog.Accounts {
			if account.Name == "Zero balance" {
				zeroID = account.ID
			}
		}
		origin, err := app.HistoryOrigin(ctx)
		if err != nil || origin == nil || zeroID == "" {
			t.Fatalf("expected origin and zero account: %+v, %q, %v", origin, zeroID, err)
		}
		snapshots, err := repo.ListDailyValuationSnapshots(ctx, origin.HouseholdID, time.Time{}, time.Time{})
		if err != nil {
			t.Fatal(err)
		}
		knownZero := false
		for _, snapshot := range snapshots {
			if snapshot.LocalDate != lastPartial {
				continue
			}
			knownZero = slices.ContainsFunc(snapshot.Items, func(item domain.DailyValuationSnapshotItem) bool {
				return item.AccountID.String() == zeroID && item.Complete && item.NativeAmount == "0" &&
					item.NativeCurrency == "CNY" && item.BaseAmountExact == "0"
			})
		}
		day, err := history.WealthHistoryOverview(ctx, analytics.WealthHistoryOverviewRequest{Date: lastPartial, CompareTo: lastComplete})
		if err != nil {
			t.Fatal(err)
		}
		if !knownZero || slices.ContainsFunc(day.Rows, func(row application.HistoricalOverviewRow) bool { return row.AccountID == zeroID }) {
			t.Fatalf("an observed zero should be retained by the close and omitted by the visible rows, known zero=%t", knownZero)
		}
		var missingPrice, missingFX bool
		for _, row := range day.Rows {
			if row.Left == nil || row.Left.BaseAmount != nil || row.Right != nil {
				continue
			}
			for _, input := range row.Left.MissingDetails {
				missingPrice = missingPrice || row.InstrumentID == unpricedID && input.Kind == "instrument_price"
				missingFX = missingFX || row.Name == "Foreign cash" && row.Kind == "balance" && input.Kind == "fx_rate" &&
					row.Left.NativeAmount != nil && *row.Left.NativeAmount == "20"
			}
		}
		series, err := history.WealthHistorySeries(ctx, analytics.WealthHistorySeriesRequest{From: lastComplete, To: lastPartial})
		if err != nil {
			t.Fatal(err)
		}
		subtotal := day.Left.DisplayValuation.NetWorth.KnownSubtotal
		if !missingPrice || !missingFX || day.Left.NetWorth != nil || subtotal == nil || subtotal.Amount != "115" || len(series.Points) != 2 {
			t.Fatalf("partial close lost a missing input, reported a value for a new row on the prior date or lost its subtotal: %+v", day.Left)
		}
		final := series.Points[1]
		if final.NetWorth != nil || final.ConnectNetWorth || final.Liabilities == nil || *final.Liabilities != "5" || !final.ConnectLiabilities {
			t.Fatalf("partial close must break net worth while retaining the liability series: %+v", final)
		}
	})

	check := func(t *testing.T, query analysis.AnalysisQueryRequest, statuses application.AssetChangeSummaryCoverage, want [3]string) {
		t.Helper()
		report, err := assets.NativeAssetChange(ctx, query)
		if err != nil {
			t.Fatal(err)
		}
		if report.SummaryCoverage != statuses || report.AttributionGap != nil || report.WaterfallReconciles || report.Summary.ChangeRate != nil {
			trend, trendErr := assets.NativeAssetTrend(ctx, analysis.NativeAssetTrendRequest{Query: query, Granularity: "day", Metric: "net_worth"})
			for _, point := range trend.Points {
				t.Logf("trend point %s: %+v", point.Period, point.DisplayValuation)
			}
			t.Fatalf("partial summary coverage or waterfall: %+v (trend error: %v)", report, trendErr)
		}
		for index, got := range []*wire.SignedMoneyView{report.Summary.BeginningValue, report.Summary.EndingValue, report.Summary.Change} {
			if want[index] == "" && got == nil || got != nil && got.Amount == want[index] && got.Currency == "CNY" {
				continue
			}
			t.Fatalf("value %d: got %+v, want %q", index, got, want[index])
		}
	}
	t.Run("closing only and both endpoints partial", func(t *testing.T) {
		check(t, analysis.AnalysisQueryRequest{From: lastComplete, To: lastPartial, IncludeCash: true},
			application.AssetChangeSummaryCoverage{BeginningValue: "ok", EndingValue: "partial", Change: "partial"},
			[3]string{"112", "115", "3"})
		check(t, analysis.AnalysisQueryRequest{From: lastPartial, To: lastPartial, IncludeCash: true},
			application.AssetChangeSummaryCoverage{BeginningValue: "partial", EndingValue: "partial", Change: "partial"},
			[3]string{"114", "115", "1"})
		check(t, analysis.AnalysisQueryRequest{From: lastPartial, To: lastPartial, ScopeKind: "instrument", ScopeID: unpricedID},
			application.AssetChangeSummaryCoverage{BeginningValue: "unavailable", EndingValue: "unavailable", Change: "unavailable"},
			[3]string{})
	})
	t.Run("opening only partial with zero change across comparable components", func(t *testing.T) {
		prices := map[string]string{"Synthetic Equity A": "20", "Synthetic Equity B": "40", "Synthetic equity without a quote": "10"}
		for _, instrument := range catalog.Instruments {
			if price, ok := prices[instrument.FullName]; ok {
				if _, err := app.AppendManualInstrumentQuote(ctx, domain.InstrumentID(instrument.ID), price, recovered, false); err != nil {
					t.Fatal(err)
				}
			}
		}
		if _, err := app.SetFXPreference(ctx, "EUR", "CNY", "manual"); err != nil {
			t.Fatal(err)
		}
		if _, err := app.AppendManualFXQuote(ctx, "EUR", "CNY", "8", recovered+"T10:00:00Z"); err != nil {
			t.Fatal(err)
		}
		if _, err := app.AppendManualFXQuote(ctx, "USD", "CNY", "5", recovered+"T10:00:00Z"); err != nil {
			t.Fatal(err)
		}
		now = now.AddDate(0, 0, 1)
		check(t, analysis.AnalysisQueryRequest{From: recovered, To: recovered, IncludeCash: true},
			application.AssetChangeSummaryCoverage{BeginningValue: "partial", EndingValue: "ok", Change: "partial"},
			[3]string{"115", "285", "0"})
	})
}
