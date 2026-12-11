package analysis

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type AssetChangesContextDTO struct {
	application.AssetChangesCalendar
	BaseCurrency string               `json:"baseCurrency"`
	ScopeKinds   []string             `json:"scopeKinds"`
	Accounts     []AssetChangesChoice `json:"accounts"`
	Instruments  []AssetChangesChoice `json:"instruments"`
	Members      []AssetChangesChoice `json:"members"`
	Currencies   []string             `json:"currencies"`
	AssetClasses []string             `json:"assetClasses"`
}

type AssetChangesChoice struct {
	ID                  string `json:"id"`
	Name                string `json:"name,omitempty"`
	FullName            string `json:"fullName,omitempty"`
	ShortName           string `json:"shortName,omitempty"`
	Archived            bool   `json:"archived"`
	Currency            string `json:"currency,omitempty"`
	Type                string `json:"type,omitempty"`
	InstitutionID       string `json:"institutionId,omitempty"`
	InstitutionName     string `json:"institutionName,omitempty"`
	Symbol              string `json:"symbol,omitempty"`
	ProviderSymbol      string `json:"providerSymbol,omitempty"`
	MarketCode          string `json:"marketCode,omitempty"`
	DisplayIconKey      string `json:"displayIconKey,omitempty"`
	UsesTypeIcon        bool   `json:"usesTypeIcon,omitempty"`
	InstitutionIconType string `json:"institutionIconType,omitempty"`
}

func (s *Service) AssetChangesContext(ctx context.Context) (AssetChangesContextDTO, error) {
	var result AssetChangesContextDTO
	err := s.app.WithRead(ctx, func(ctx context.Context) error {
		calendar, err := s.app.AssetChangesCalendar(ctx)
		if err != nil {
			return err
		}
		household, err := s.app.Household(ctx)
		if err != nil {
			return err
		}
		accounts, err := s.app.ListAccounts(ctx, domain.AccountFilter{IncludeArchived: true})
		if err != nil {
			return err
		}
		instruments, err := s.app.ListInstruments(ctx, true)
		if err != nil {
			return err
		}
		members, err := s.app.ListMembers(ctx, true)
		if err != nil {
			return err
		}
		result = AssetChangesContextDTO{
			AssetChangesCalendar: calendar, BaseCurrency: household.BaseCurrency.String(),
			ScopeKinds: []string{string(domain.ScopeHousehold), string(domain.ScopeAccount), string(domain.ScopeInstrument)},
			Accounts:   make([]AssetChangesChoice, 0, len(accounts)), Instruments: make([]AssetChangesChoice, 0, len(instruments)),
			Members: make([]AssetChangesChoice, 0, len(members)), AssetClasses: []string{"cash"},
		}
		for _, record := range accounts {
			account := record.Account
			iconKey, usesTypeIcon := wire.AccountDisplayIcon(account, record.InstitutionIconKey)
			choice := AssetChangesChoice{
				ID: account.ID.String(), Name: account.Name, Archived: account.ArchivedAt != nil,
				Currency: account.DefaultCurrency.String(), Type: account.AccountType.String(), InstitutionName: record.InstitutionName,
				DisplayIconKey: iconKey, UsesTypeIcon: usesTypeIcon,
				InstitutionIconType: wire.InheritedInstitutionIconType(account, record.InstitutionIconType),
			}
			if account.InstitutionID != nil {
				choice.InstitutionID = account.InstitutionID.String()
			}
			result.Accounts = append(result.Accounts, choice)
		}
		for _, item := range instruments {
			iconKey := wire.StringFromPtr(item.IconKey)
			usesTypeIcon := iconKey == ""
			if iconKey == "" {
				iconKey = domain.DefaultInstrumentIcon(item.Type)
			}
			result.Instruments = append(result.Instruments, AssetChangesChoice{
				ID: item.ID.String(), FullName: item.Name, ShortName: item.ShortName, Archived: item.ArchivedAt != nil,
				Currency: item.QuoteCurrency.String(), Type: string(item.Type),
				Symbol: wire.StringFromPtr(item.Symbol), ProviderSymbol: wire.StringFromPtr(item.ProviderSymbol),
				MarketCode: wire.StringFromPtr(item.MarketCode), DisplayIconKey: iconKey, UsesTypeIcon: usesTypeIcon,
			})
		}
		for _, member := range members {
			iconKey := wire.StringFromPtr(member.IconKey)
			if iconKey == "" {
				iconKey = domain.DefaultMemberIcon
			}
			result.Members = append(result.Members, AssetChangesChoice{
				ID: member.ID.String(), Name: member.Name, Archived: member.ArchivedAt != nil, DisplayIconKey: iconKey,
			})
		}
		for _, currency := range domain.SupportedCurrencies() {
			result.Currencies = append(result.Currencies, currency.String())
		}
		for _, assetClass := range domain.AllInstrumentTypes() {
			result.AssetClasses = append(result.AssetClasses, string(assetClass))
		}
		return nil
	})
	return result, apierror.Wrap(err)
}

type NativeAssetChangeDTO struct {
	AssetChangeDTO
	application.AssetChangesOpening
	SummaryCoverage     application.AssetChangeSummaryCoverage `json:"summaryCoverage"`
	AttributedTotal     *wire.SignedMoneyView                  `json:"attributedTotal,omitempty"`
	AttributionGap      *wire.SignedMoneyView                  `json:"attributionGap,omitempty"`
	WaterfallReconciles bool                                   `json:"waterfallReconciles"`
}

func (s *Service) NativeAssetChange(ctx context.Context, request AnalysisQueryRequest) (NativeAssetChangeDTO, error) {
	query, err := request.ToDomain()
	if err != nil {
		return NativeAssetChangeDTO{}, apierror.Wrap(err)
	}
	result, err := s.app.NativeAssetChange(ctx, query)
	if err != nil {
		return NativeAssetChangeDTO{}, apierror.Wrap(err)
	}
	return NativeAssetChangeDTO{
		AssetChangeDTO: fromAssetChange(result.AssetChangeResult), AssetChangesOpening: result.AssetChangesOpening,
		SummaryCoverage: result.SummaryCoverage,
		AttributedTotal: wire.FromSignedMoneyPtr(result.AttributedTotal), AttributionGap: wire.FromSignedMoneyPtr(result.AttributionGap),
		WaterfallReconciles: result.WaterfallReconciles,
	}, nil
}

type NativeAssetDriverRequest struct {
	Query     AnalysisQueryRequest `json:"query"`
	DriverKey string               `json:"driverKey"`
}

type NativeAssetDriverDTO struct {
	AssetDriverDetailDTO
	ActivityRefs  []CategoryActivityRefDTO `json:"activityRefs"`
	ComponentDays []AssetResidualDetailDTO `json:"componentDays"`
}

func (s *Service) NativeAssetDriverDetail(ctx context.Context, request NativeAssetDriverRequest) (NativeAssetDriverDTO, error) {
	query, err := request.Query.ToDomain()
	if err != nil {
		return NativeAssetDriverDTO{}, apierror.Wrap(err)
	}
	result, evidence, err := s.app.NativeAssetDriverDetail(ctx, query, request.DriverKey)
	if err != nil {
		return NativeAssetDriverDTO{}, apierror.Wrap(err)
	}
	return NativeAssetDriverDTO{
		AssetDriverDetailDTO: fromAssetDriverDetail(result),
		ActivityRefs:         fromCategoryActivityRefs(evidence.ActivityRefs), ComponentDays: fromAssetResidualDetails(evidence.ComponentDays),
	}, nil
}

type NativeAssetTrendRequest struct {
	Query       AnalysisQueryRequest `json:"query"`
	Granularity string               `json:"granularity"`
	Metric      string               `json:"metric"`
}

func (s *Service) NativeAssetTrend(ctx context.Context, request NativeAssetTrendRequest) (AssetTrendDTO, error) {
	return s.AssetTrend(ctx, request.Query, request.Granularity, request.Metric)
}

type NativeAssetStructureRequest struct {
	Query       AnalysisQueryRequest `json:"query"`
	Granularity string               `json:"granularity"`
}

func (s *Service) NativeAssetStructure(ctx context.Context, request NativeAssetStructureRequest) (application.AssetStructureResult, error) {
	query, err := request.Query.ToDomain()
	if err != nil {
		return application.AssetStructureResult{}, apierror.Wrap(err)
	}
	result, err := s.app.AssetStructure(ctx, query, application.AssetTrendGranularity(request.Granularity))
	return result, apierror.Wrap(err)
}

type NativeAssetCategoriesRequest struct {
	Query        AnalysisQueryRequest `json:"query"`
	CategoryType string               `json:"categoryType"`
}

func (s *Service) NativeAssetCategories(ctx context.Context, request NativeAssetCategoriesRequest) (CategoriesDTO, error) {
	return s.Categories(ctx, request.Query, request.CategoryType)
}

type NativeAssetCategoryDetailRequest struct {
	NativeAssetCategoriesRequest
	RowKey string `json:"rowKey"`
}

func (s *Service) NativeAssetCategoryDetail(ctx context.Context, request NativeAssetCategoryDetailRequest) (CategoryDetailDTO, error) {
	return s.CategoryDetail(ctx, request.Query, request.CategoryType, request.RowKey)
}
