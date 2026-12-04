// Package instrument adapts internal/application.Service's Instrument
// identity CRUD, icon, and quote-source surface for the Desktop IPC boundary.
package instrument

import (
	"context"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/catalog"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type Service struct {
	app *application.Service
}

func NewService(app *application.Service) *Service {
	return &Service{app: app}
}

// InstrumentRequest mirrors application.InstrumentInput. Replace=true means
// "this is the complete form state" (matches InstrumentInput.Replace); when
// false and used for an update, zero-valued fields keep the current value.
type InstrumentRequest struct {
	Replace        bool    `json:"replace,omitempty"`
	ShortName      *string `json:"shortName,omitempty"`
	Name           string  `json:"name"`
	Type           string  `json:"type"`
	MetalTemplate  string  `json:"metalTemplate,omitempty"`
	QuantityUnit   string  `json:"quantityUnit,omitempty"`
	QuoteCurrency  string  `json:"quoteCurrency"`
	Symbol         *string `json:"symbol,omitempty"`
	MarketCode     *string `json:"marketCode,omitempty"`
	CountryCode    *string `json:"countryCode,omitempty"`
	ISIN           *string `json:"isin,omitempty"`
	Note           *string `json:"note,omitempty"`
	IconKey        *string `json:"iconKey,omitempty"`
	SortOrder      int     `json:"sortOrder,omitempty"`
	QuoteSource    string  `json:"quoteSource,omitempty"`
	ProviderKey    *string `json:"providerKey,omitempty"`
	ProviderSymbol *string `json:"providerSymbol,omitempty"`
}

func (r InstrumentRequest) toApplicationInput() application.InstrumentInput {
	return application.InstrumentInput{
		Replace: r.Replace, Name: r.Name, ShortName: r.ShortName, Type: r.Type, QuoteCurrency: r.QuoteCurrency, MetalTemplate: r.MetalTemplate, QuantityUnit: r.QuantityUnit,
		Symbol: wire.StringFromPtr(r.Symbol), MarketCode: wire.StringFromPtr(r.MarketCode),
		CountryCode: wire.StringFromPtr(r.CountryCode), ISIN: wire.StringFromPtr(r.ISIN),
		Note: r.Note, IconKey: wire.StringFromPtr(r.IconKey), SortOrder: r.SortOrder,
		AutomaticIcon: r.IconKey != nil && strings.TrimSpace(*r.IconKey) == "",
		QuoteSource:   r.QuoteSource, ProviderKey: wire.StringFromPtr(r.ProviderKey), ProviderSymbol: wire.StringFromPtr(r.ProviderSymbol),
	}
}

func (s *Service) CreateInstrument(ctx context.Context, request InstrumentRequest) (wire.InstrumentDTO, error) {
	instrument, err := s.app.CreateInstrument(ctx, request.toApplicationInput())
	if err != nil {
		return wire.InstrumentDTO{}, apierror.Wrap(err)
	}
	return wire.FromInstrument(instrument), nil
}

func (s *Service) UpdateInstrument(ctx context.Context, id string, request InstrumentRequest) (wire.InstrumentDTO, error) {
	instrumentID, err := domain.ParseInstrumentID(id)
	if err != nil {
		return wire.InstrumentDTO{}, apierror.Wrap(err)
	}
	instrument, err := s.app.UpdateInstrument(ctx, instrumentID, request.toApplicationInput())
	if err != nil {
		return wire.InstrumentDTO{}, apierror.Wrap(err)
	}
	return wire.FromInstrument(instrument), nil
}

func (s *Service) ListInstruments(ctx context.Context, includeArchived bool) ([]wire.InstrumentDTO, error) {
	instruments, err := s.app.ListInstruments(ctx, includeArchived)
	if err != nil {
		return nil, apierror.Wrap(err)
	}
	ownership, err := s.app.InstrumentProductOwnership(ctx)
	if err != nil {
		return nil, apierror.Wrap(err)
	}
	result := wire.FromInstruments(instruments)
	for n := range result {
		result[n].ManagedProductID = ownership[result[n].ID]
	}
	return result, nil
}

type ManagementCatalog struct {
	Instruments     []wire.InstrumentDTO `json:"instruments"`
	InstrumentTypes []string             `json:"instrumentTypes"`
	QuoteSources    []string             `json:"quoteSources"`
	Providers       []string             `json:"providers"`
	Countries       []string             `json:"countries"`
	Markets         []string             `json:"markets"`
	MarketTimezones map[string]string    `json:"marketTimezones"`
}

func (s *Service) ManagementCatalog(ctx context.Context) (ManagementCatalog, error) {
	instruments, err := s.ListInstruments(ctx, true)
	if err != nil {
		return ManagementCatalog{}, err
	}
	if instruments == nil {
		instruments = []wire.InstrumentDTO{}
	}
	options := catalog.NewService().Catalog()
	zones := make(map[string]string)
	for _, item := range instruments {
		if item.MarketCode != nil {
			if schedule, ok := domain.EquitySessionScheduleForMarket(*item.MarketCode); ok {
				zones[*item.MarketCode] = schedule.Timezone
			}
		}
	}
	return ManagementCatalog{Instruments: instruments, InstrumentTypes: options.InstrumentTypes, QuoteSources: options.QuoteSources,
		Providers: options.InstrumentProviders, Countries: options.InstrumentCountryCodes, Markets: options.InstrumentMarketCodes, MarketTimezones: zones}, nil
}

func (s *Service) ArchiveInstrument(ctx context.Context, id string, archived bool) error {
	instrumentID, err := domain.ParseInstrumentID(id)
	if err != nil {
		return apierror.Wrap(err)
	}
	return apierror.Wrap(s.app.ArchiveInstrument(ctx, instrumentID, archived))
}

// MetalQuotePreviewDTO includes the unit and currency so stale form responses
// cannot be mistaken for a price for a different selection.
type MetalQuotePreviewDTO struct {
	UnitPrice      string `json:"unitPrice"`
	Currency       string `json:"currency"`
	QuantityUnit   string `json:"quantityUnit"`
	QuotedAt       string `json:"quotedAt"`
	ConversionJSON string `json:"conversionJSON"`
}

func (s *Service) PreviewMetalQuote(ctx context.Context, template, unit, currency string) (MetalQuotePreviewDTO, error) {
	quote, evidence, err := s.app.PreviewMetalQuote(ctx, template, unit, currency)
	if err != nil {
		return MetalQuotePreviewDTO{}, apierror.Wrap(err)
	}
	return MetalQuotePreviewDTO{UnitPrice: quote.Price.Canonical(), Currency: quote.Currency.String(), QuantityUnit: unit, QuotedAt: wire.FormatTime(quote.QuotedAt), ConversionJSON: evidence}, nil
}
