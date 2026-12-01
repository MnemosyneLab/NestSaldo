package application

import (
	"cmp"
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type MarketCatalogInstrument struct {
	Instrument       domain.Instrument
	ManagedProductID string
	CurrentQuote     *domain.InstrumentQuote
}

type MarketCatalogFX struct {
	CurrencyA, CurrencyB domain.CurrencyCode
	SourceKind           domain.QuoteSourceKind
	CurrentQuote         *domain.FXQuote
}

type MarketCatalog struct {
	Instruments                       []MarketCatalogInstrument
	FXPairs                           []MarketCatalogFX
	BaseCurrency                      domain.CurrencyCode
	Timezone, HistoryStartDate, Today string
	FXProvider                        string
}

// MarketCatalog reads a local portfolio snapshot and groups quotes by stable
// instrument and normalized FX pair. It makes no provider requests or writes.
func (s *Service) MarketCatalog(ctx context.Context) (MarketCatalog, error) {
	var result MarketCatalog
	err := s.WithRead(ctx, func(ctx context.Context) error {
		snapshot, household, err := s.portfolioSnapshot(ctx)
		if err != nil {
			return err
		}
		if household == nil {
			return onboardingRequired()
		}
		if snapshot.Origin == nil {
			return missingHistoryOrigin()
		}
		location, err := time.LoadLocation(snapshot.Origin.Timezone)
		if err != nil {
			return err
		}
		managed, err := s.InstrumentProductOwnership(ctx)
		if err != nil {
			return err
		}
		result = MarketCatalog{
			BaseCurrency: household.BaseCurrency, Timezone: snapshot.Origin.Timezone, FXProvider: s.FXProviderKey(),
			HistoryStartDate: snapshot.Origin.StartedAt.In(location).Format(time.DateOnly), Today: s.clock().In(location).Format(time.DateOnly),
		}
		for _, instrument := range snapshot.Instruments {
			if instrument.ArchivedAt != nil {
				continue
			}
			result.Instruments = append(result.Instruments, MarketCatalogInstrument{Instrument: instrument, ManagedProductID: managed[instrument.ID.String()]})
		}
		return s.loadMarketCatalogQuotes(snapshot, &result)
	})
	return result, err
}

type catalogFXPair struct{ a, b domain.CurrencyCode }

func (s *Service) loadMarketCatalogQuotes(snapshot domain.PortfolioSnapshot, result *MarketCatalog) error {
	pairs := map[catalogFXPair]domain.FXPreference{}
	byPair := map[catalogFXPair][]domain.FXQuote{}
	for _, preference := range snapshot.FXPreferences {
		pairs[catalogFXPair{preference.CurrencyA, preference.CurrencyB}] = preference
	}
	for _, stored := range snapshot.FXQuotes {
		a, b, err := domain.NormalizeFXPair(stored.BaseCurrency, stored.QuoteCurrency)
		if err != nil {
			return err
		}
		pair := catalogFXPair{a, b}
		byPair[pair] = append(byPair[pair], stored)
		if _, exists := pairs[pair]; !exists {
			pairs[pair] = domain.FXPreference{}
		}
	}
	_, missing, err := s.valuation.ValueAccounts(snapshot)
	if err != nil {
		return err
	}
	for _, issue := range missing {
		if issue.Kind == domain.MissingFXRate {
			a, b, err := domain.NormalizeFXPair(issue.BaseCurrency, issue.QuoteCurrency)
			if err != nil {
				return err
			}
			pair := catalogFXPair{a, b}
			if _, exists := pairs[pair]; !exists {
				pairs[pair] = domain.FXPreference{}
			}
		}
	}
	selectedFX := make(map[catalogFXPair]*domain.FXQuote, len(pairs))
	for pair, preference := range pairs {
		selected := selectFXQuote(preference, byPair[pair], pair.a, pair.b, result.FXProvider, nil)
		selectedFX[pair] = selected
		result.FXPairs = append(result.FXPairs, MarketCatalogFX{CurrencyA: pair.a, CurrencyB: pair.b, SourceKind: preference.SourceKind, CurrentQuote: selected})
	}
	slices.SortFunc(result.FXPairs, func(left, right MarketCatalogFX) int {
		return cmp.Or(cmp.Compare(left.CurrencyA, right.CurrencyA), cmp.Compare(left.CurrencyB, right.CurrencyB))
	})
	byInstrument := make(map[domain.InstrumentID][]domain.InstrumentQuote)
	for _, stored := range snapshot.InstrumentQuotes {
		byInstrument[stored.InstrumentID] = append(byInstrument[stored.InstrumentID], stored)
	}
	for i := range result.Instruments {
		item := &result.Instruments[i]
		selected := selectInstrumentQuote(item.Instrument, byInstrument[item.Instrument.ID])
		if convertedMetalRequiresFX(item.Instrument, selected) {
			a, b, err := domain.NormalizeFXPair("USD", item.Instrument.QuoteCurrency)
			if err != nil {
				return err
			}
			if selectedFX[catalogFXPair{a, b}] == nil {
				continue
			}
		}
		item.CurrentQuote = selected
	}
	return nil
}
