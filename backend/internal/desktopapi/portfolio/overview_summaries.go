package portfolio

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type OverviewSummariesDTO struct {
	AsOf      string                 `json:"asOf"`
	LocalDate string                 `json:"localDate"`
	Timezone  string                 `json:"timezone"`
	Liquidity []OverviewLiquidityDTO `json:"liquidity"`
	Upcoming  OverviewUpcomingDTO    `json:"upcoming"`
}

type OverviewLiquidityDTO struct {
	HorizonOn               string          `json:"horizonOn"`
	Status                  string          `json:"status"`
	FullUnreserved          *wire.MoneyView `json:"fullUnreserved,omitempty"`
	KnownUnreservedSubtotal *wire.MoneyView `json:"knownUnreservedSubtotal,omitempty"`
	UnknownSourceCount      int             `json:"unknownSourceCount"`
}

type OverviewUpcomingDTO struct {
	Attention     int    `json:"attention"`
	DataChecks    int    `json:"dataChecks"`
	Scheduled     int    `json:"scheduled"`
	Completeness  string `json:"completeness"`
	WindowStartOn string `json:"windowStartOn"`
	WindowEndOn   string `json:"windowEndOn"`
}

func (s *Service) OverviewSummaries(ctx context.Context) (OverviewSummariesDTO, error) {
	capture, err := s.app.UpcomingActionsRead(ctx)
	if err != nil {
		return OverviewSummariesDTO{}, apierror.Wrap(err)
	}
	liquidity, upcoming := capture.Liquidity, capture.Actions
	standard, err := domain.LiquidityHorizons(liquidity.LocalDate, nil)
	if err != nil {
		return OverviewSummariesDTO{}, apierror.Wrap(err)
	}
	result := OverviewSummariesDTO{
		AsOf: wire.FormatTime(liquidity.AsOf), LocalDate: liquidity.LocalDate, Timezone: liquidity.Timezone,
		Liquidity: make([]OverviewLiquidityDTO, 0, 2),
		Upcoming: OverviewUpcomingDTO{
			Attention: upcoming.Counts.Attention, DataChecks: upcoming.Counts.DataChecks, Scheduled: upcoming.Counts.Scheduled,
			Completeness: string(upcoming.Completeness), WindowStartOn: upcoming.WindowStartOn, WindowEndOn: upcoming.WindowEndOn,
		},
	}
	// The Overview uses the first and last standard horizons (today and +30).
	for _, value := range liquidity.Buckets {
		if value.HorizonOn != standard[0] && value.HorizonOn != standard[len(standard)-1] {
			continue
		}
		result.Liquidity = append(result.Liquidity, OverviewLiquidityDTO{
			HorizonOn: value.HorizonOn, Status: string(value.Status),
			FullUnreserved: wire.FromMoneyPtr(value.FullUnreserved), KnownUnreservedSubtotal: wire.FromMoneyPtr(value.KnownUnreservedSubtotal),
			UnknownSourceCount: value.UnknownSourceCount,
		})
	}
	return result, nil
}
