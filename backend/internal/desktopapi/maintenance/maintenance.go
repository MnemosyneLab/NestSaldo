package maintenance

import (
	"context"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/catalog"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/marketdata"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/preview"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/quote"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type Service struct {
	app       *application.Service
	snapshots preview.Store[*snapshotReview]
}

func NewService(app *application.Service) *Service { return &Service{app: app} }

func (s *Service) Health(ctx context.Context) (marketdata.MarketDataHealthReportDTO, error) {
	report, err := s.app.ScanMarketDataHealth(ctx)
	return marketdata.HealthReportDTO(report), apierror.Wrap(err)
}

type MarketInstrumentDTO struct {
	wire.InstrumentDTO
	CurrentQuote *wire.InstrumentQuoteDTO `json:"currentQuote,omitempty"`
}

type MarketFXPairDTO struct {
	CurrencyA    string           `json:"currencyA"`
	CurrencyB    string           `json:"currencyB"`
	SourceKind   string           `json:"sourceKind,omitempty"`
	CurrentQuote *wire.FXQuoteDTO `json:"currentQuote,omitempty"`
}

type MarketCatalogDTO struct {
	Instruments         []MarketInstrumentDTO `json:"instruments"`
	FXPairs             []MarketFXPairDTO     `json:"fxPairs"`
	Currencies          []string              `json:"currencies"`
	InstrumentProviders []string              `json:"instrumentProviders"`
	QuoteSources        []string              `json:"quoteSources"`
	BaseCurrency        string                `json:"baseCurrency"`
	Timezone            string                `json:"timezone"`
	HistoryStartDate    string                `json:"historyStartDate"`
	Today               string                `json:"today"`
	FXProvider          string                `json:"fxProvider"`
}

func (s *Service) Catalog(ctx context.Context) (MarketCatalogDTO, error) {
	data, err := s.app.MarketCatalog(ctx)
	if err != nil {
		return MarketCatalogDTO{}, apierror.Wrap(err)
	}
	options := catalog.NewService().Catalog()
	result := MarketCatalogDTO{
		Instruments: make([]MarketInstrumentDTO, 0, len(data.Instruments)), FXPairs: make([]MarketFXPairDTO, 0, len(data.FXPairs)),
		Currencies: options.Currencies, InstrumentProviders: options.InstrumentProviders, QuoteSources: options.QuoteSources,
		BaseCurrency: data.BaseCurrency.String(), Timezone: data.Timezone, HistoryStartDate: data.HistoryStartDate, Today: data.Today, FXProvider: data.FXProvider,
	}
	for _, item := range data.Instruments {
		instrument := wire.FromInstrument(item.Instrument)
		instrument.ManagedProductID = item.ManagedProductID
		result.Instruments = append(result.Instruments, MarketInstrumentDTO{InstrumentDTO: instrument, CurrentQuote: wire.FromInstrumentQuotePtr(item.CurrentQuote)})
	}
	for _, pair := range data.FXPairs {
		result.FXPairs = append(result.FXPairs, MarketFXPairDTO{
			CurrencyA: pair.CurrencyA.String(), CurrencyB: pair.CurrencyB.String(), SourceKind: string(pair.SourceKind), CurrentQuote: wire.FromFXQuotePtr(pair.CurrentQuote),
		})
	}
	return result, nil
}

type MarketTargetRequest struct {
	Kind         string `json:"kind"`
	InstrumentID string `json:"instrumentId,omitempty"`
	CurrencyA    string `json:"currencyA,omitempty"`
	CurrencyB    string `json:"currencyB,omitempty"`
}

func (r MarketTargetRequest) validate() error {
	switch r.Kind {
	case "instrument":
		if r.CurrencyA != "" || r.CurrencyB != "" {
			return invalid("kind", "an instrument target has no FX pair")
		}
		_, err := domain.ParseInstrumentID(r.InstrumentID)
		return err
	case "fx":
		if r.InstrumentID != "" {
			return invalid("kind", "an FX target has no instrument")
		}
		a, err := domain.ParseSupportedCurrency(r.CurrencyA)
		if err != nil {
			return err
		}
		b, err := domain.ParseSupportedCurrency(r.CurrencyB)
		if err != nil {
			return err
		}
		_, _, err = domain.NormalizeFXPair(a, b)
		return err
	default:
		return invalid("kind", "choose an instrument or FX pair")
	}
}

func invalid(field, message string) error {
	return &domain.Error{Code: domain.ErrValidation, Field: field, Message: message}
}

type MarketDetailRequest struct {
	MarketTargetRequest
	Range        string `json:"range,omitempty"`
	SourceFilter string `json:"sourceFilter,omitempty"`
}

type MarketDetailDTO struct {
	InstrumentQuote *wire.InstrumentQuoteDTO `json:"instrumentQuote,omitempty"`
	FXQuote         *wire.FXQuoteDTO         `json:"fxQuote,omitempty"`
	FXDisplayRate   string                   `json:"fxDisplayRate,omitempty"`
	FXAvailability  *fxAvailabilityDTO       `json:"fxAvailability,omitempty"`
	Series          quote.QuoteSeriesDTO     `json:"series"`
}

type fxDateRangeDTO struct {
	Start string `json:"start"`
	End   string `json:"end"`
}

type fxAvailabilityDTO struct {
	CurrentAvailable bool             `json:"currentAvailable"`
	OpeningAnchor    string           `json:"openingAnchor,omitempty"`
	OpeningMissing   bool             `json:"openingMissing"`
	OpeningWork      []fxDateRangeDTO `json:"openingWork,omitempty"`
	Missing          []fxDateRangeDTO `json:"missing,omitempty"`
	PendingDate      string           `json:"pendingDate,omitempty"`
	NextCheckAt      string           `json:"nextCheckAt,omitempty"`
	NeedsManual      bool             `json:"needsManual"`
	Unavailable      bool             `json:"unavailable"`
}

func fxDateRanges(ranges []application.DateRange) []fxDateRangeDTO {
	result := make([]fxDateRangeDTO, 0, len(ranges))
	for _, span := range ranges {
		result = append(result, fxDateRangeDTO{Start: string(span.Start), End: string(span.End)})
	}
	return result
}

func fxAvailability(value *application.FXPairAvailability) *fxAvailabilityDTO {
	if value == nil {
		return nil
	}
	result := &fxAvailabilityDTO{CurrentAvailable: value.CurrentAvailable, OpeningAnchor: value.OpeningAnchor,
		OpeningMissing: value.OpeningMissing, OpeningWork: fxDateRanges(value.OpeningWork), Missing: fxDateRanges(value.Missing),
		PendingDate: value.PendingDate, NeedsManual: value.NeedsManual, Unavailable: value.Unavailable}
	if !value.NextCheckAt.IsZero() {
		result.NextCheckAt = value.NextCheckAt.Format(time.RFC3339Nano)
	}
	return result
}

func (s *Service) Detail(ctx context.Context, request MarketDetailRequest) (MarketDetailDTO, error) {
	if err := request.validate(); err != nil {
		return MarketDetailDTO{}, apierror.Wrap(err)
	}
	if request.Range == "" {
		request.Range = string(domain.Trend30Days)
	}
	service := quote.NewService(s.app)
	var result MarketDetailDTO
	err := s.app.WithRead(ctx, func(ctx context.Context) error {
		var err error
		if request.Kind == "instrument" {
			result.InstrumentQuote, err = service.CurrentInstrumentQuote(ctx, request.InstrumentID)
			if err == nil {
				result.Series, err = service.InstrumentQuoteSeries(ctx, request.InstrumentID, request.Range, request.SourceFilter)
			}
		} else {
			base, _ := domain.ParseSupportedCurrency(request.CurrencyA)
			counter, _ := domain.ParseSupportedCurrency(request.CurrencyB)
			var observation *domain.FXQuote
			observation, err = s.app.CurrentFXQuote(ctx, base, counter)
			if err == nil && observation != nil {
				result.FXQuote = wire.FromFXQuotePtr(observation)
				result.FXDisplayRate, err = application.FXRateInDirection(*observation, base, counter)
			}
			err = apierror.Wrap(err)
			if err == nil {
				result.Series, err = service.FXQuoteSeries(ctx, request.CurrencyA, request.CurrencyB, request.Range, request.SourceFilter)
			}
			if err == nil {
				status, statusErr := s.app.FXAvailability(ctx, domain.CurrencyCode(request.CurrencyA), domain.CurrencyCode(request.CurrencyB))
				result.FXAvailability, err = fxAvailability(status), apierror.Wrap(statusErr)
			}
		}
		return err
	})
	return result, err
}

type ManualQuoteRequest struct {
	MarketTargetRequest
	UnitPrice string `json:"unitPrice,omitempty"`
	Rate      string `json:"rate,omitempty"`
	QuotedAt  string `json:"quotedAt"`
	Delayed   bool   `json:"delayed,omitempty"`
}

type ManualQuoteDTO struct {
	InstrumentQuote *wire.InstrumentQuoteDTO `json:"instrumentQuote,omitempty"`
	FXQuote         *wire.FXQuoteDTO         `json:"fxQuote,omitempty"`
	RepricingError  string                   `json:"repricingError,omitempty"`
}

func (s *Service) SaveManual(ctx context.Context, request ManualQuoteRequest) (ManualQuoteDTO, error) {
	if err := request.validate(); err != nil {
		return ManualQuoteDTO{}, apierror.Wrap(err)
	}
	if strings.TrimSpace(request.QuotedAt) == "" {
		return ManualQuoteDTO{}, apierror.Wrap(invalid("quotedAt", "choose a quote date"))
	}
	if request.Kind == "instrument" {
		if request.Rate != "" {
			return ManualQuoteDTO{}, apierror.Wrap(invalid("rate", "an instrument quote requires a unit price"))
		}
		value, err := quote.NewService(s.app).AppendManualInstrumentQuote(ctx, request.InstrumentID, request.UnitPrice, request.QuotedAt, request.Delayed)
		if err != nil {
			return ManualQuoteDTO{}, err
		}
		return ManualQuoteDTO{InstrumentQuote: &value}, nil
	}
	if request.UnitPrice != "" || request.Delayed {
		return ManualQuoteDTO{}, apierror.Wrap(invalid("rate", "an FX quote requires an exchange rate"))
	}
	value, err := s.app.AppendManualFXQuoteWithReceipt(ctx, request.CurrencyA, request.CurrencyB, request.Rate, request.QuotedAt)
	if value.ID == "" && err != nil {
		return ManualQuoteDTO{}, apierror.Wrap(err)
	}
	result := wire.FromFXQuote(value)
	return ManualQuoteDTO{FXQuote: &result, RepricingError: safeErrorCode(err)}, nil
}

type MarketSourceRequest struct {
	MarketTargetRequest
	SourceKind     string  `json:"sourceKind"`
	ProviderKey    *string `json:"providerKey,omitempty"`
	ProviderSymbol *string `json:"providerSymbol,omitempty"`
}

type MarketSourceDTO struct {
	Instrument     *wire.InstrumentDTO   `json:"instrument,omitempty"`
	FXPreference   *wire.FXPreferenceDTO `json:"fxPreference,omitempty"`
	RepricingError string                `json:"repricingError,omitempty"`
}

func (s *Service) SetSource(ctx context.Context, request MarketSourceRequest) (MarketSourceDTO, error) {
	if err := request.validate(); err != nil {
		return MarketSourceDTO{}, apierror.Wrap(err)
	}
	source, err := domain.ParseQuoteSourceKind(request.SourceKind)
	if err != nil {
		return MarketSourceDTO{}, apierror.Wrap(err)
	}
	if request.Kind == "instrument" {
		id, err := domain.ParseInstrumentID(request.InstrumentID)
		if err != nil {
			return MarketSourceDTO{}, apierror.Wrap(err)
		}
		value, err := s.app.PatchInstrument(ctx, id, application.InstrumentPatch{
			QuoteSource: application.StringField{Op: application.FieldSet, Value: string(source)},
			ProviderKey: sourceField(request.ProviderKey), ProviderSymbol: sourceField(request.ProviderSymbol),
		})
		if err != nil {
			return MarketSourceDTO{}, apierror.Wrap(err)
		}
		result := wire.FromInstrument(value)
		return MarketSourceDTO{Instrument: &result}, nil
	}
	if request.ProviderKey != nil || request.ProviderSymbol != nil {
		return MarketSourceDTO{}, apierror.Wrap(invalid("providerKey", "the FX provider is selected in Settings"))
	}
	value, err := s.app.SetFXPreferenceWithReceipt(ctx, request.CurrencyA, request.CurrencyB, string(source))
	if value.HouseholdID == "" && err != nil {
		return MarketSourceDTO{}, apierror.Wrap(err)
	}
	result := wire.FromFXPreference(value)
	return MarketSourceDTO{FXPreference: &result, RepricingError: safeErrorCode(err)}, nil
}

func sourceField(value *string) application.StringField {
	if value == nil {
		return application.StringField{}
	}
	if strings.TrimSpace(*value) == "" {
		return application.StringField{Op: application.FieldClear}
	}
	return application.StringField{Op: application.FieldSet, Value: *value}
}

func safeErrorCode(err error) string {
	if err == nil {
		return ""
	}
	return apierror.Wrap(err).(*apierror.WireError).Code
}
