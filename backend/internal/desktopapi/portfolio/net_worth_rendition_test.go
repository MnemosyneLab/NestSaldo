package portfolio

import (
	"reflect"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func TestNetWorthTrendRenditionKeepsDailyGapsAndSamplesOnlyRealCloses(t *testing.T) {
	t.Parallel()
	zero, err := domain.ParseSignedMoney("0", "CNY")
	if err != nil {
		t.Fatal(err)
	}
	known := &domain.MoneyView{Amount: "2", Currency: "CNY"}
	points := []domain.NetWorthTrendPoint{
		{LocalDate: "2026-10-30", Complete: true, NetWorth: &zero},
		{LocalDate: "2026-10-31", DisplayValuation: domain.HouseholdDisplayValuation{NetWorth: domain.ValuationAmount{KnownSubtotal: known}}},
		{LocalDate: "2026-11-01", DisplayValuation: domain.HouseholdDisplayValuation{NetWorth: domain.ValuationAmount{Total: known}}},
		{LocalDate: "2026-11-02"},
		{LocalDate: "2026-11-03", Complete: true, NetWorth: &zero},
		{LocalDate: "2026-11-04", Current: true, Complete: true, NetWorth: &zero},
	}
	coverage, weekly, monthly := netWorthTrendRendition(points)
	if coverage != (NetWorthTrendCoverageDTO{TotalDays: 5, ValuedDays: 3, MissingDays: 2}) {
		t.Fatalf("coverage = %+v", coverage)
	}
	if !reflect.DeepEqual(weekly, []string{"2026-11-01", "2026-11-03"}) ||
		!reflect.DeepEqual(monthly, []string{"2026-10-30", "2026-11-03"}) {
		t.Fatalf("sampled date selection: weekly=%v monthly=%v", weekly, monthly)
	}
}
