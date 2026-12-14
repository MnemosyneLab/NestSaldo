package account

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/catalog"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type ListRowDTO struct {
	wire.AccountRecordDTO
	DisplayValue    *wire.AccountDisplayValueDTO `json:"displayValue,omitempty"`
	BaseValue       *wire.MoneyView              `json:"baseValue,omitempty"`
	MemberBaseValue *wire.SignedMoneyView        `json:"memberBaseValue,omitempty"`
	Complete        bool                         `json:"complete"`
}

func (s *Service) ListRows(ctx context.Context, request AccountFilterRequest) ([]ListRowDTO, error) {
	filter, err := request.ToDomain()
	if err != nil {
		return nil, apierror.Wrap(err)
	}
	views, err := s.app.ListAccountViews(ctx, filter)
	if err != nil {
		return nil, apierror.Wrap(err)
	}
	return fromAccountViews(views), nil
}

func fromAccountViews(views []application.AccountView) []ListRowDTO {
	rows := make([]ListRowDTO, 0, len(views))
	for _, view := range views {
		row := ListRowDTO{AccountRecordDTO: wire.FromAccountRecord(view.Record)}
		if valuation := view.Valuation; valuation != nil {
			row.DisplayValue = wire.FromAccountDisplayValue(valuation.DisplayValue)
			row.BaseValue = wire.FromMoneyView(valuation.BaseValue)
			row.MemberBaseValue = wire.FromSignedMoneyView(view.MemberBaseValue)
			row.Complete = valuation.Complete
		}
		rows = append(rows, row)
	}
	return rows
}

type OwnershipPreviewDTO struct {
	wire.OwnershipShareDTO
	OpeningAmount *wire.MoneyView `json:"openingAmount,omitempty"`
}

func PreviewOwnership(request CreateAccountRequest) ([]OwnershipPreviewDTO, error) {
	input, err := request.toApplicationInput()
	if err != nil {
		return nil, apierror.Wrap(err)
	}
	shares, err := application.PreviewAccountOwnership(input)
	if err != nil {
		return nil, apierror.Wrap(err)
	}
	result := make([]OwnershipPreviewDTO, len(shares))
	for i, share := range shares {
		result[i] = OwnershipPreviewDTO{
			OwnershipShareDTO: wire.FromOwnershipShare(share.OwnershipShare),
			OpeningAmount:     wire.FromMoneyView(share.OpeningAmount),
		}
	}
	return result, nil
}

type DetailDTO struct {
	Record           wire.AccountRecordDTO                `json:"record"`
	Valuation        *wire.AccountValuationDTO            `json:"valuation,omitempty"`
	CashBalances     []wire.AccountCashValueDTO           `json:"cashBalances"`
	ValuationDate    string                               `json:"valuationDate,omitempty"`
	CompositionChart *application.AccountCompositionChart `json:"compositionChart,omitempty"`
}

func (s *Service) Detail(ctx context.Context, rawID string) (DetailDTO, error) {
	id, err := domain.ParseAccountID(rawID)
	if err != nil {
		return DetailDTO{}, apierror.Wrap(err)
	}
	detail, err := s.app.ReadAccountDetail(ctx, id)
	if err != nil {
		return DetailDTO{}, apierror.Wrap(err)
	}
	result := DetailDTO{
		Record:        wire.FromAccountRecord(detail.Record),
		CashBalances:  wire.FromAccountCashValues(detail.CashBalances),
		ValuationDate: detail.ValuationDate,
	}
	if detail.Valuation != nil {
		valuation := wire.FromAccountValuation(*detail.Valuation)
		result.Valuation = &valuation
		result.CompositionChart, err = application.NativeAccountCompositionChart(detail.Valuation.Composition)
		if err != nil {
			return DetailDTO{}, apierror.Wrap(err)
		}
	}
	return result, nil
}

type OptionsDTO struct {
	AccountTypes         []string                        `json:"accountTypes"`
	AccountCombinations  []catalog.AccountCombinationDTO `json:"accountCombinations"`
	Currencies           []string                        `json:"currencies"`
	BaseCurrency         string                          `json:"baseCurrency"`
	Timezone             string                          `json:"timezone"`
	HistoryStartDate     string                          `json:"historyStartDate"`
	Today                string                          `json:"today"`
	Members              []wire.MemberDTO                `json:"members"`
	Institutions         []wire.InstitutionDTO           `json:"institutions"`
	Groups               []wire.GroupDTO                 `json:"groups"`
	DefaultInstitutionID string                          `json:"defaultInstitutionId,omitempty"`
	DefaultGroupID       string                          `json:"defaultGroupId,omitempty"`
	Icons                []string                        `json:"icons"`
	DefaultIconsByType   map[string]string               `json:"defaultIconsByType"`
}

func (s *Service) Options(ctx context.Context) (OptionsDTO, error) {
	household, err := s.app.Household(ctx)
	if err != nil {
		return OptionsDTO{}, apierror.Wrap(err)
	}
	origin, err := s.app.HistoryOrigin(ctx)
	if err != nil {
		return OptionsDTO{}, apierror.Wrap(err)
	}
	if origin == nil {
		return OptionsDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"})
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return OptionsDTO{}, apierror.Wrap(err)
	}
	// Include archived references so existing accounts continue to show the
	// selected member, institution or group during edits. Writes still check
	// that newly selected references are active.
	members, err := s.app.ListMembers(ctx, true)
	if err != nil {
		return OptionsDTO{}, apierror.Wrap(err)
	}
	institutions, err := s.app.ListInstitutions(ctx, true)
	if err != nil {
		return OptionsDTO{}, apierror.Wrap(err)
	}
	groups, err := s.app.ListGroups(ctx, true)
	if err != nil {
		return OptionsDTO{}, apierror.Wrap(err)
	}
	choices := catalog.NewService().Catalog()
	defaultIconsByType := make(map[string]string, len(choices.AccountTypes))
	for _, accountType := range choices.AccountTypes {
		defaultIconsByType[accountType] = domain.DefaultAccountIcon(domain.AccountType(accountType))
	}
	// Onboarding inserts both defaults first, using the same creation time
	// as the history origin. The persisted identity survives directory renames.
	var defaultInstitution, defaultGroup string
	for _, institution := range institutions {
		if institution.ArchivedAt == nil && institution.SortOrder == 0 && institution.CreatedAt.Equal(origin.CreatedAt) {
			defaultInstitution = institution.ID.String()
			break
		}
	}
	for _, group := range groups {
		if group.ArchivedAt == nil && group.SortOrder == 0 && group.CreatedAt.Equal(origin.CreatedAt) {
			defaultGroup = group.ID.String()
			break
		}
	}
	return OptionsDTO{
		AccountTypes: choices.AccountTypes, AccountCombinations: choices.AccountCombinations, Currencies: choices.Currencies,
		BaseCurrency: household.BaseCurrency.String(), Timezone: origin.Timezone,
		HistoryStartDate: origin.StartedAt.In(location).Format(time.DateOnly), Today: time.Now().In(location).Format(time.DateOnly),
		Members: wire.FromMembers(members), Institutions: wire.FromInstitutions(institutions), Groups: wire.FromGroups(groups),
		DefaultInstitutionID: defaultInstitution, DefaultGroupID: defaultGroup,
		Icons: domain.SupportedIconKeys(), DefaultIconsByType: defaultIconsByType,
	}, nil
}
