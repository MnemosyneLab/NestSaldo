package investment

import (
	"context"
	"errors"
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analytics"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/instrument"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/quote"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type Service struct{ app *application.Service }

func NewService(app *application.Service) *Service { return &Service{app: app} }

type ListRequest struct {
	AccountID     *string `json:"accountId,omitempty"`
	IncludeClosed bool    `json:"includeClosed,omitempty"`
}

type SummaryDTO struct {
	Currency        string                  `json:"currency"`
	Valuation       wire.ValuationAmountDTO `json:"valuation"`
	MissingInputs   []wire.MissingInputDTO  `json:"missingInputs"`
	InstrumentCount int                     `json:"instrumentCount"`
	PositionCount   int                     `json:"positionCount"`
}

type RowDTO struct {
	analytics.InstrumentHoldingsDTO
	BaseValue        *wire.MoneyView        `json:"baseValue,omitempty"`
	WeightBPS        *int                   `json:"weightBps,omitempty"`
	PriceEvidence    *wire.QuoteEvidenceDTO `json:"priceEvidence,omitempty"`
	ManagedProductID string                 `json:"managedProductId,omitempty"`
}

type ListDTO struct {
	Summary  SummaryDTO `json:"summary"`
	Holdings []RowDTO   `json:"holdings"`
}

func (s *Service) List(ctx context.Context, request ListRequest) (ListDTO, error) {
	var accountID *domain.AccountID
	if request.AccountID != nil {
		parsed, err := domain.ParseAccountID(*request.AccountID)
		if err != nil {
			return ListDTO{}, apierror.Wrap(err)
		}
		accountID = &parsed
	}
	data, err := s.app.InvestmentAssets(ctx, accountID, nil, request.IncludeClosed)
	if err != nil {
		return ListDTO{}, apierror.Wrap(err)
	}
	managed, err := s.app.InstrumentProductOwnership(ctx)
	if err != nil {
		return ListDTO{}, apierror.Wrap(err)
	}
	result := ListDTO{
		Summary: SummaryDTO{
			Currency: data.Portfolio.Currency.String(), Valuation: wire.FromValuationAmount(data.Portfolio.DisplayValuation),
			MissingInputs: wire.FromMissingInputs(data.Portfolio.MissingInputs), InstrumentCount: len(data.Positions),
		},
		Holdings: make([]RowDTO, 0, len(data.Positions)),
	}
	for _, position := range data.Positions {
		result.Holdings = append(result.Holdings, rowDTO(position, managed[position.Holdings.InstrumentID.String()]))
		result.Summary.PositionCount += len(position.Holdings.Holdings)
	}
	return result, nil
}

func rowDTO(position application.InvestmentPosition, managed string) RowDTO {
	return RowDTO{
		InstrumentHoldingsDTO: analytics.FromInstrumentHoldings(position.Holdings),
		BaseValue:             wire.FromMoneyView(position.BaseValue), WeightBPS: position.WeightBPS,
		PriceEvidence: wire.FromQuoteEvidence(position.PriceEvidence), ManagedProductID: managed,
	}
}

type DetailRequest struct {
	InstrumentID string `json:"instrumentId"`
	Range        string `json:"range,omitempty"`
	Section      string `json:"section,omitempty"`
}

type DetailDTO struct {
	Instrument  wire.InstrumentDTO       `json:"instrument"`
	Position    *RowDTO                  `json:"position,omitempty"`
	LatestQuote *wire.InstrumentQuoteDTO `json:"latestQuote,omitempty"`
	QuoteSeries quote.QuoteSeriesDTO     `json:"quoteSeries"`
}

func (s *Service) Detail(ctx context.Context, request DetailRequest) (DetailDTO, error) {
	switch request.Section {
	case "", "instrument", "position", "prices":
	default:
		return DetailDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrValidation, Field: "section", Message: "invalid investment detail section"})
	}
	id, err := domain.ParseInstrumentID(request.InstrumentID)
	if err != nil {
		return DetailDTO{}, apierror.Wrap(err)
	}
	item, product, err := s.app.ReadInstrument(ctx, id)
	if err != nil {
		var problem *domain.Error
		if errors.As(err, &problem) && problem.Code == domain.ErrNotFound {
			err = &domain.Error{Code: domain.ErrNotFound, Field: "instrumentId", Message: "instrument was not found"}
		}
		return DetailDTO{}, apierror.Wrap(err)
	}
	result := DetailDTO{Instrument: wire.FromInstrument(item), QuoteSeries: quote.QuoteSeriesDTO{
		Points: []quote.QuoteSeriesPointDTO{}, Observations: []quote.QuoteSeriesPointDTO{},
	}}
	if product != nil {
		result.Instrument.ManagedProductID = product.ID.String()
	}
	if request.Section == "" || request.Section == "position" {
		data, err := s.app.InvestmentAssets(ctx, nil, &id, true)
		if err != nil {
			return DetailDTO{}, apierror.Wrap(err)
		}
		if len(data.Positions) > 0 {
			row := rowDTO(data.Positions[0], result.Instrument.ManagedProductID)
			result.Position = &row
		}
	}
	if request.Section == "instrument" || request.Section == "position" {
		return result, nil
	}
	quotes := quote.NewService(s.app)
	result.LatestQuote, err = quotes.CurrentInstrumentQuote(ctx, id.String())
	if err != nil {
		return DetailDTO{}, err
	}
	rangeKey := request.Range
	if strings.TrimSpace(rangeKey) == "" {
		rangeKey = string(domain.TrendOneYear)
	}
	if request.Section == "prices" {
		result.QuoteSeries, err = quotes.InstrumentQuoteChart(ctx, id.String(), rangeKey)
	} else {
		result.QuoteSeries, err = quotes.InstrumentQuoteSeries(ctx, id.String(), rangeKey, "")
	}
	return result, err
}

func (s *Service) CreateInstrument(ctx context.Context, request instrument.InstrumentRequest) (wire.InstrumentDTO, error) {
	if (request.QuoteSource != "" && request.QuoteSource != string(domain.QuoteSourceManual)) ||
		request.ProviderKey != nil || request.ProviderSymbol != nil || request.Replace {
		return wire.InstrumentDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrValidation, Field: "quoteSource", Message: "choose a manually priced instrument"})
	}
	return instrument.NewService(s.app).CreateInstrument(ctx, request)
}
