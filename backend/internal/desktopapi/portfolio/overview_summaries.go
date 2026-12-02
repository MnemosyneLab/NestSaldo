package portfolio

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
)

type OverviewSummariesDTO struct {
	AsOf      string              `json:"asOf"`
	LocalDate string              `json:"localDate"`
	Timezone  string              `json:"timezone"`
	Upcoming  OverviewUpcomingDTO `json:"upcoming"`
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
	upcoming := capture.Actions
	result := OverviewSummariesDTO{
		AsOf: wire.FormatTime(upcoming.AsOf), LocalDate: upcoming.LocalDate, Timezone: upcoming.Timezone,
		Upcoming: OverviewUpcomingDTO{
			Attention: upcoming.Counts.Attention, DataChecks: upcoming.Counts.DataChecks, Scheduled: upcoming.Counts.Scheduled,
			Completeness: string(upcoming.Completeness), WindowStartOn: upcoming.WindowStartOn, WindowEndOn: upcoming.WindowEndOn,
		},
	}
	return result, nil
}
