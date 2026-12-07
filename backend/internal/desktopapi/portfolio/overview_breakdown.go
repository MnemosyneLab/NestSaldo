package portfolio

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type NativeOverviewDTO struct {
	OverviewDTO
	AssetCategories []OverviewCategoryDTO  `json:"assetCategories"`
	DebtCategories  []OverviewCategoryDTO  `json:"debtCategories"`
	ByMember        []OverviewBreakdownDTO `json:"byMember"`
	ByInstitution   []OverviewBreakdownDTO `json:"byInstitution"`
	ByGroup         []OverviewBreakdownDTO `json:"byGroup"`
	ByAccountType   []OverviewBreakdownDTO `json:"byAccountType"`
}

type OverviewCategoryDTO struct {
	Key              string  `json:"key"`
	Amount           *string `json:"amount"`
	ShareRatio       string  `json:"shareRatio,omitempty"`
	MissingCount     int     `json:"missingCount"`
	ProvisionalCount int     `json:"provisionalCount"`
}

type OverviewBreakdownDTO struct {
	wire.BreakdownDTO
	HasKnownValue       bool   `json:"hasKnownValue"`
	MissingCount        int    `json:"missingCount"`
	IconKey             string `json:"iconKey,omitempty"`
	InstitutionIconType string `json:"institutionIconType,omitempty"`
}

func (s *Service) NativeOverview(ctx context.Context, request account.AccountFilterRequest) (NativeOverviewDTO, error) {
	value, err := s.readOverview(ctx, request)
	if err != nil {
		return NativeOverviewDTO{}, err
	}
	overview := fromOverview(value)
	for i, label := range value.AccountLabels {
		overview.AccountLabels[i].AccountType = string(label.AccountType)
	}
	return NativeOverviewDTO{
		OverviewDTO:     overview,
		AssetCategories: fromOverviewCategories(value.AssetCategories),
		DebtCategories:  fromOverviewCategories(value.DebtCategories),
		ByMember:        fromOverviewBreakdown(value.ByMember),
		ByInstitution:   fromOverviewBreakdown(value.ByInstitution),
		ByGroup:         fromOverviewBreakdown(value.ByGroup),
		ByAccountType:   fromOverviewBreakdown(value.ByAccountType),
	}, nil
}

func fromOverviewBreakdown(values []domain.BreakdownItem) []OverviewBreakdownDTO {
	result := make([]OverviewBreakdownDTO, 0, len(values))
	for _, value := range values {
		result = append(result, OverviewBreakdownDTO{
			BreakdownDTO:        wire.FromBreakdown(value),
			HasKnownValue:       value.OverviewCoverage.HasKnownValue,
			MissingCount:        value.OverviewCoverage.MissingCount,
			IconKey:             value.OverviewIconKey,
			InstitutionIconType: string(value.OverviewIconType),
		})
	}
	return result
}

func fromOverviewCategories(values []domain.OverviewCategory) []OverviewCategoryDTO {
	result := make([]OverviewCategoryDTO, 0, len(values))
	for _, value := range values {
		row := OverviewCategoryDTO{Key: value.Key, ShareRatio: value.ShareRatio,
			MissingCount: value.MissingCount, ProvisionalCount: value.ProvisionalCount}
		if value.Amount != nil {
			amount := value.Amount.String()
			row.Amount = &amount
		}
		result = append(result, row)
	}
	return result
}
