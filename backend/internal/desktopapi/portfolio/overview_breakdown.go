package portfolio

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type NativeOverviewDTO struct {
	OverviewDTO
	ByMember      []OverviewBreakdownDTO `json:"byMember"`
	ByInstitution []OverviewBreakdownDTO `json:"byInstitution"`
	ByGroup       []OverviewBreakdownDTO `json:"byGroup"`
	ByAccountType []OverviewBreakdownDTO `json:"byAccountType"`
}

type OverviewBreakdownDTO struct {
	wire.BreakdownDTO
	HasKnownValue bool `json:"hasKnownValue"`
	MissingCount  int  `json:"missingCount"`
}

func (s *Service) NativeOverview(ctx context.Context, request account.AccountFilterRequest) (NativeOverviewDTO, error) {
	value, err := s.readOverview(ctx, request)
	if err != nil {
		return NativeOverviewDTO{}, err
	}
	return NativeOverviewDTO{
		OverviewDTO:   fromOverview(value),
		ByMember:      fromOverviewBreakdown(value.ByMember),
		ByInstitution: fromOverviewBreakdown(value.ByInstitution),
		ByGroup:       fromOverviewBreakdown(value.ByGroup),
		ByAccountType: fromOverviewBreakdown(value.ByAccountType),
	}, nil
}

func fromOverviewBreakdown(values []domain.BreakdownItem) []OverviewBreakdownDTO {
	result := make([]OverviewBreakdownDTO, 0, len(values))
	for _, value := range values {
		result = append(result, OverviewBreakdownDTO{
			BreakdownDTO:  wire.FromBreakdown(value),
			HasKnownValue: value.OverviewCoverage.HasKnownValue,
			MissingCount:  value.OverviewCoverage.MissingCount,
		})
	}
	return result
}
