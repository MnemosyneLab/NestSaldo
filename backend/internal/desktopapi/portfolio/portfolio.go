// Package portfolio adapts internal/application.Service's read-only
// Overview/Portfolio/NetWorthTrend surface for the Desktop IPC boundary. It
// has no mutation methods.
package portfolio

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type Service struct {
	app *application.Service
}

func NewService(app *application.Service) *Service {
	return &Service{app: app}
}

// OverviewDTO mirrors domain.OverviewResult.
type OverviewDTO struct {
	DisplayValuation  wire.HouseholdDisplayValuationDTO `json:"displayValuation,omitempty"`
	Currency          string                            `json:"currency"`
	AccountCount      int                               `json:"accountCount"`
	Complete          bool                              `json:"complete"`
	MissingInputs     []wire.MissingInputDTO            `json:"missingInputs"`
	Assets            string                            `json:"assets"`
	Liabilities       string                            `json:"liabilities"`
	NetWorth          string                            `json:"netWorth"`
	AssetsByType      []wire.BreakdownDTO               `json:"assetsByType"`
	AssetComposition  AssetCompositionDTO               `json:"assetComposition"`
	LiabilitiesByType []wire.BreakdownDTO               `json:"liabilitiesByType"`
	ByMember          []wire.BreakdownDTO               `json:"byMember"`
	ByInstitution     []wire.BreakdownDTO               `json:"byInstitution"`
	ByGroup           []wire.BreakdownDTO               `json:"byGroup"`
	ByAccountType     []wire.BreakdownDTO               `json:"byAccountType"`
	RecentActivities  []wire.ActivityDTO                `json:"recentActivities"`
	AccountLabels     []OverviewNamedDTO                `json:"accountLabels"`
	InstrumentLabels  []OverviewInstrumentLabelDTO      `json:"instrumentLabels"`
	HoldingLabels     []OverviewHoldingLabelDTO         `json:"holdingLabels"`

	PriceReferenceDates     domain.ReferenceDates        `json:"priceReferenceDates,omitzero"`
	FXReferenceDates        domain.ReferenceDates        `json:"fxReferenceDates,omitzero"`
	ValuationReadDate       string                       `json:"valuationReadDate,omitempty"`
	ValuationReadAt         string                       `json:"valuationReadAt,omitempty"`
	ValuationTimezone       string                       `json:"valuationTimezone,omitempty"`
	HistoryOriginDate       string                       `json:"historyOriginDate,omitempty"`
	HistoryLastClosedDate   string                       `json:"historyLastClosedDate,omitempty"`
	TrendPresets            []domain.OverviewTrendPreset `json:"trendPresets,omitempty"`
	OldestCarriedMarketDate *string                      `json:"oldestCarriedMarketDate,omitempty"`
}

type OverviewNamedDTO struct {
	BalanceSheetRole string `json:"balanceSheetRole,omitempty"`
	AccountType      string `json:"accountType,omitempty"`
	ID               string `json:"id"`
	Name             string `json:"name"`
}

type OverviewInstrumentLabelDTO struct {
	ProviderSymbol string `json:"providerSymbol,omitempty"`
	ShortName      string `json:"shortName,omitempty"`
	ID             string `json:"id"`
	Name           string `json:"name"`
	Symbol         string `json:"symbol,omitempty"`
	QuoteSource    string `json:"quoteSource,omitempty"`
}

type OverviewHoldingLabelDTO struct {
	ID           string `json:"id"`
	AccountID    string `json:"accountId"`
	InstrumentID string `json:"instrumentId"`
	Name         string `json:"name"`
}

func fromOverview(value domain.OverviewResult) OverviewDTO {
	assets, liabilities, netWorth := value.Assets.String(), value.Liabilities.String(), value.NetWorth.String()
	if value.Assets.IsZero() {
		assets = "0"
	}
	if value.Liabilities.IsZero() {
		liabilities = "0"
	}
	if value.NetWorth.IsZero() {
		netWorth = "0"
	}
	accountLabels := make([]OverviewNamedDTO, 0, len(value.AccountLabels))
	for _, label := range value.AccountLabels {
		accountLabels = append(accountLabels, OverviewNamedDTO{ID: label.ID, Name: label.Name, BalanceSheetRole: string(label.BalanceSheetRole)})
	}
	instrumentLabels := make([]OverviewInstrumentLabelDTO, 0, len(value.InstrumentLabels))
	for _, label := range value.InstrumentLabels {
		instrumentLabels = append(instrumentLabels, OverviewInstrumentLabelDTO{ID: label.ID, Name: label.Name, ShortName: label.ShortName, Symbol: label.Symbol, ProviderSymbol: label.ProviderSymbol, QuoteSource: string(label.QuoteSource)})
	}
	holdingLabels := make([]OverviewHoldingLabelDTO, 0, len(value.HoldingLabels))
	for _, label := range value.HoldingLabels {
		holdingLabels = append(holdingLabels, OverviewHoldingLabelDTO{ID: label.ID, AccountID: label.AccountID, InstrumentID: label.InstrumentID, Name: label.Name})
	}
	return OverviewDTO{
		DisplayValuation: wire.FromHouseholdDisplay(value.DisplayValuation),
		Currency:         value.Currency.String(), AccountCount: value.AccountCount, Complete: value.Complete,
		MissingInputs: wire.FromMissingInputs(value.MissingInputs),
		Assets:        assets, Liabilities: liabilities, NetWorth: netWorth,
		AssetComposition: fromAssetComposition(value.AssetComposition),
		AssetsByType:     wire.FromBreakdowns(value.AssetsByType), LiabilitiesByType: wire.FromBreakdowns(value.LiabilitiesByType), ByMember: wire.FromBreakdowns(value.ByMember),
		ByInstitution: wire.FromBreakdowns(value.ByInstitution), ByGroup: wire.FromBreakdowns(value.ByGroup),
		ByAccountType:    wire.FromBreakdowns(value.ByAccountType),
		RecentActivities: wire.FromActivities(value.RecentActivities),
		AccountLabels:    accountLabels, InstrumentLabels: instrumentLabels, HoldingLabels: holdingLabels,
		PriceReferenceDates: value.DisplayValuation.NetWorth.Quality.PriceReferenceDates,
		FXReferenceDates:    value.DisplayValuation.NetWorth.Quality.FXReferenceDates,
		ValuationReadDate:   value.ValuationReadDate, ValuationReadAt: wire.FormatTime(value.ValuationReadAt),
		ValuationTimezone: value.ValuationTimezone, HistoryOriginDate: value.HistoryOriginDate,
		HistoryLastClosedDate: value.HistoryLastClosedDate, TrendPresets: value.TrendPresets,
		OldestCarriedMarketDate: value.DisplayValuation.NetWorth.Quality.OldestCarriedMarketDate,
	}
}

func (s *Service) Overview(ctx context.Context, request account.AccountFilterRequest) (OverviewDTO, error) {
	result, err := s.readOverview(ctx, request)
	if err != nil {
		return OverviewDTO{}, err
	}
	return fromOverview(result), nil
}

func (s *Service) readOverview(ctx context.Context, request account.AccountFilterRequest) (domain.OverviewResult, error) {
	filter, err := request.ToDomain()
	if err != nil {
		return domain.OverviewResult{}, apierror.Wrap(err)
	}
	result, err := s.app.Overview(ctx, filter)
	if err != nil {
		return domain.OverviewResult{}, apierror.Wrap(err)
	}
	return result, nil
}

// PortfolioDTO mirrors domain.PortfolioValuation.
type PortfolioDTO struct {
	DisplayValuation wire.ValuationAmountDTO    `json:"displayValuation,omitempty"`
	Currency         string                     `json:"currency"`
	ValuedSubtotal   *wire.MoneyView            `json:"valuedSubtotal,omitempty"`
	Complete         bool                       `json:"complete"`
	Accounts         []wire.AccountValuationDTO `json:"accounts"`
	MissingInputs    []wire.MissingInputDTO     `json:"missingInputs"`
	ByCurrency       []wire.AllocationDTO       `json:"byCurrency"`
	ByCountry        []wire.AllocationDTO       `json:"byCountry"`
	ByInstrumentType []wire.AllocationDTO       `json:"byInstrumentType"`
}

func fromPortfolio(value domain.PortfolioValuation) PortfolioDTO {
	return PortfolioDTO{
		DisplayValuation: wire.FromValuationAmount(value.DisplayValuation),
		Currency:         value.Currency.String(), ValuedSubtotal: wire.FromMoneyView(value.ValuedSubtotal), Complete: value.Complete,
		Accounts: wire.FromAccountValuations(value.Accounts), MissingInputs: wire.FromMissingInputs(value.MissingInputs),
		ByCurrency: wire.FromAllocations(value.ByCurrency), ByCountry: wire.FromAllocations(value.ByCountry),
		ByInstrumentType: wire.FromAllocations(value.ByInstrumentType),
	}
}

func (s *Service) Portfolio(ctx context.Context, request account.AccountFilterRequest) (PortfolioDTO, error) {
	filter, err := request.ToDomain()
	if err != nil {
		return PortfolioDTO{}, apierror.Wrap(err)
	}
	result, err := s.app.Portfolio(ctx, filter)
	if err != nil {
		return PortfolioDTO{}, apierror.Wrap(err)
	}
	return fromPortfolio(result), nil
}

// NetWorthTrendPointDTO mirrors domain.NetWorthTrendPoint.
type NetWorthTrendPointDTO struct {
	DisplayValuation wire.HouseholdDisplayValuationDTO `json:"displayValuation,omitempty"`
	CutoffAt         string                            `json:"cutoffAt,omitempty"`
	Current          bool                              `json:"current"`
	LocalDate        string                            `json:"localDate"`
	NetWorth         *wire.SignedMoneyView             `json:"netWorth,omitempty"`
	Assets           *wire.MoneyView                   `json:"assets,omitempty"`
	Liabilities      *wire.MoneyView                   `json:"liabilities,omitempty"`
	Status           string                            `json:"status"`
	Complete         bool                              `json:"complete"`
	MissingCount     int                               `json:"missingCount"`
}

// NetWorthTrendDTO mirrors domain.NetWorthTrend.
type NetWorthTrendDTO struct {
	CurrentDate        string                   `json:"currentDate,omitempty"`
	ValuationTimezone  string                   `json:"valuationTimezone,omitempty"`
	HistoricalCoverage NetWorthTrendCoverageDTO `json:"historicalCoverage"`
	WeeklyDates        []string                 `json:"weeklyDates"`
	MonthlyDates       []string                 `json:"monthlyDates"`
	EstimatedChange    *wire.SignedMoneyView    `json:"estimatedChange,omitempty"`
	StartDate          string                   `json:"startDate"`
	EndDate            string                   `json:"endDate"`
	Complete           bool                     `json:"complete"`
	SummaryReason      string                   `json:"summaryReason,omitempty"`
	Range              string                   `json:"range"`
	Currency           string                   `json:"currency"`
	Points             []NetWorthTrendPointDTO  `json:"points"`
	Start              *wire.SignedMoneyView    `json:"start,omitempty"`
	End                *wire.SignedMoneyView    `json:"end,omitempty"`
	Change             *wire.SignedMoneyView    `json:"change,omitempty"`
}

func fromNetWorthTrend(result domain.NetWorthTrend) NetWorthTrendDTO {
	points := make([]NetWorthTrendPointDTO, 0, len(result.Points))
	for _, point := range result.Points {
		points = append(points, NetWorthTrendPointDTO{
			DisplayValuation: wire.FromHouseholdDisplay(point.DisplayValuation),
			CutoffAt:         wire.FormatTime(point.CutoffAt),
			LocalDate:        point.LocalDate,
			Current:          point.Current,
			NetWorth:         wire.FromSignedMoneyPtr(point.NetWorth),
			Assets:           wire.FromMoneyPtr(point.Assets),
			Liabilities:      wire.FromMoneyPtr(point.Liabilities),
			Status:           string(point.Status),
			Complete:         point.Complete,
			MissingCount:     point.MissingCount,
		})
	}
	var change *wire.SignedMoneyView
	if result.Change != nil {
		view := wire.FromSignedMoney(*result.Change)
		change = &view
	}
	coverage, weeklyDates, monthlyDates := netWorthTrendRendition(result.Points)
	return NetWorthTrendDTO{
		CurrentDate: result.CurrentDate, ValuationTimezone: result.ValuationTimezone,
		HistoricalCoverage: coverage, WeeklyDates: weeklyDates, MonthlyDates: monthlyDates,
		EstimatedChange: wire.FromSignedMoneyPtr(result.EstimatedChange),
		Range:           string(result.Range), Currency: result.Currency.String(), Points: points,
		StartDate: result.StartDate, EndDate: result.EndDate, Complete: result.Complete, SummaryReason: result.SummaryReason,
		Start: wire.FromSignedMoneyPtr(result.Start), End: wire.FromSignedMoneyPtr(result.End), Change: change,
	}
}

func (s *Service) NetWorthTrend(ctx context.Context, trendRange string) (NetWorthTrendDTO, error) {
	parsed, err := domain.ParseTrendRange(trendRange)
	if err != nil {
		return NetWorthTrendDTO{}, apierror.Wrap(err)
	}
	result, err := s.app.NetWorthTrend(ctx, parsed)
	if err != nil {
		return NetWorthTrendDTO{}, apierror.Wrap(err)
	}
	return fromNetWorthTrend(result), nil
}

// PortfolioTrendPointDTO mirrors domain.PortfolioTrendPoint.
type PortfolioTrendPointDTO struct {
	Current          bool                    `json:"current,omitempty"`
	DisplayValuation wire.ValuationAmountDTO `json:"displayValuation,omitempty"`
	LocalDate        string                  `json:"localDate"`
	ValuedSubtotal   *wire.MoneyView         `json:"valuedSubtotal,omitempty"`
	Status           string                  `json:"status"`
	Complete         bool                    `json:"complete"`
	MissingCount     int                     `json:"missingCount"`
}

// PortfolioTrendDTO mirrors domain.PortfolioTrend.
type PortfolioTrendDTO struct {
	Range    string                   `json:"range"`
	Currency string                   `json:"currency"`
	Points   []PortfolioTrendPointDTO `json:"points"`
}

func (s *Service) PortfolioTrend(ctx context.Context, trendRange string) (PortfolioTrendDTO, error) {
	parsed, err := domain.ParseTrendRange(trendRange)
	if err != nil {
		return PortfolioTrendDTO{}, apierror.Wrap(err)
	}
	result, err := s.app.PortfolioTrend(ctx, parsed)
	if err != nil {
		return PortfolioTrendDTO{}, apierror.Wrap(err)
	}
	points := make([]PortfolioTrendPointDTO, 0, len(result.Points))
	for _, point := range result.Points {
		points = append(points, PortfolioTrendPointDTO{
			Current: point.Current, DisplayValuation: wire.FromValuationAmount(point.DisplayValuation),
			LocalDate:      point.LocalDate,
			ValuedSubtotal: wire.FromMoneyPtr(point.ValuedSubtotal),
			Status:         string(point.Status),
			Complete:       point.Complete,
			MissingCount:   point.MissingCount,
		})
	}
	return PortfolioTrendDTO{Range: string(result.Range), Currency: result.Currency.String(), Points: points}, nil
}
