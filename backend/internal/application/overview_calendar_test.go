package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func TestOverviewUsesOneLedgerLocalValuationTimeAndInclusivePresets(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	*now = time.Date(2025, 1, 2, 22, 0, 0, 0, time.UTC)
	overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "CNY", "20")
	if _, err := s.CaptureSyntheticOrigin(ctx, "Pacific/Kiritimati"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 3, 30, 10, 0, 0, 0, time.UTC)
	result, err := s.Overview(ctx, domain.AccountFilter{})
	if err != nil {
		t.Fatal(err)
	}
	if !result.ValuationReadAt.Equal(*now) || result.ValuationReadDate != "2026-03-31" ||
		result.ValuationTimezone != "Pacific/Kiritimati" || result.HistoryOriginDate != "2025-01-03" || result.HistoryLastClosedDate != "2026-03-30" {
		t.Fatalf("as-of and calendar metadata: %+v", result)
	}
	if len(result.TrendPresets) != 7 ||
		result.TrendPresets[0] != (domain.OverviewTrendPreset{Key: "1d", From: "2026-03-31", To: "2026-03-31"}) ||
		result.TrendPresets[1] != (domain.OverviewTrendPreset{Key: "1w", From: "2026-03-25", To: "2026-03-31"}) ||
		result.TrendPresets[2] != (domain.OverviewTrendPreset{Key: "1m", From: "2026-03-01", To: "2026-03-31"}) ||
		result.TrendPresets[6] != (domain.OverviewTrendPreset{Key: "all", From: "2025-01-03", To: "2026-03-31"}) {
		t.Fatalf("trend presets: %+v", result.TrendPresets)
	}
	trend, err := s.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-03-30:2026-03-31"))
	if err != nil {
		t.Fatal(err)
	}
	if len(trend.Points) != 2 || trend.CurrentDate != result.ValuationReadDate || trend.ValuationTimezone != result.ValuationTimezone ||
		trend.StartDate != "2026-03-30" || trend.EndDate != "2026-03-31" || trend.Change != nil || trend.SummaryReason != "missing_boundary" {
		t.Fatalf("trend for selected bounds: %+v", trend)
	}
	gap, live := trend.Points[0], trend.Points[1]
	if gap.Status != domain.TrendPointMissing || !gap.CutoffAt.IsZero() || gap.DisplayValuation.NetWorth.Total != nil ||
		!live.Current || !live.CutoffAt.Equal(result.ValuationReadAt) || live.NetWorth == nil || live.NetWorth.CanonicalAmount() != "20" {
		t.Fatalf("derived gap and live point: %+v / %+v", gap, live)
	}
}
