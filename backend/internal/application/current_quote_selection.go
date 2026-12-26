package application

import (
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// Resolve daily overlays before comparing them with realtime observations.
// Pairwise daily-source overrides mixed with timestamp comparisons form a cycle.
type currentQuoteOrder struct {
	source              domain.QuoteSourceKind
	provider            string
	binding             int
	quotedAt, createdAt time.Time
	id, date            string
	rawAt               time.Time
	revision            int
}

type currentQuoteGroup struct {
	daily, converted bool
	provider         string
	binding          int
}

type currentQuoteCandidate[T any] struct {
	value T
	order currentQuoteOrder
}

type currentQuoteSelection[T any] struct {
	candidates map[currentQuoteGroup]currentQuoteCandidate[T]
}

func (s *currentQuoteSelection[T]) add(value T, order currentQuoteOrder) {
	// A revision is local to one provider and binding. Select each stream
	// independently before comparing against other sources at the same time.
	var group currentQuoteGroup
	group.daily = order.date != ""
	group.converted = !group.daily && !order.rawAt.IsZero()
	if !group.daily && order.source == domain.QuoteSourceProvider {
		group.provider = strings.ToLower(strings.TrimSpace(order.provider))
		// Legacy realtime rows may participate only in the first binding.
		group.binding = max(1, order.binding)
	}
	if s.candidates == nil {
		s.candidates = make(map[currentQuoteGroup]currentQuoteCandidate[T])
	}
	candidate, exists := s.candidates[group]
	previous := candidate.order
	later := false
	switch {
	case !exists:
		later = true
	case group.daily && order.date != previous.date:
		later = order.date > previous.date
	case group.converted && !order.rawAt.Equal(previous.rawAt):
		later = order.rawAt.After(previous.rawAt)
	case group.converted && order.revision != previous.revision:
		later = order.revision > previous.revision
	case group.converted:
		later = order.createdAt.After(previous.createdAt) || (order.createdAt.Equal(previous.createdAt) && order.id > previous.id)
	case group.provider != "" && order.quotedAt.Equal(previous.quotedAt) && order.revision != previous.revision:
		later = order.revision > previous.revision
	default:
		later = currentQuoteLater(order.source, order.quotedAt, order.createdAt, order.id, previous.source, previous.quotedAt, previous.createdAt, previous.id)
		if group.daily && order.source != previous.source && (order.source == domain.QuoteSourceAgent || previous.source == domain.QuoteSourceAgent) {
			later = order.source == domain.QuoteSourceAgent
		}
	}
	if later {
		s.candidates[group] = currentQuoteCandidate[T]{value, order}
	}
}

func (s *currentQuoteSelection[T]) selected() T {
	var value T
	var best currentQuoteOrder
	found := false
	for _, candidate := range s.candidates {
		order := candidate.order
		if !found || currentQuoteLater(order.source, order.quotedAt, order.createdAt, order.id, best.source, best.quotedAt, best.createdAt, best.id) {
			value, best, found = candidate.value, order, true
		}
	}
	return value
}

func instrumentQuoteOrder(q domain.InstrumentQuote) currentQuoteOrder {
	order := currentQuoteOrder{source: q.SourceKind, provider: q.SourceKey, binding: q.BindingRevision, quotedAt: q.QuotedAt, createdAt: q.CreatedAt, id: q.ID.String(), revision: q.Revision}
	if q.ObservationKind == string(InstrumentObservationClose) {
		order.date = q.EffectiveDate
	} else if q.SourceKind == domain.QuoteSourceProvider {
		order.rawAt, _ = domain.MetalConversionRawQuotedAt(q.ConversionJSON)
	}
	return order
}

func fxQuoteOrder(q domain.FXQuote) currentQuoteOrder {
	order := currentQuoteOrder{source: q.SourceKind, provider: q.SourceKey, quotedAt: q.QuotedAt, createdAt: q.CreatedAt, id: q.ID.String(), revision: q.Revision}
	if q.ObservationKind == string(FXObservationDailyReference) {
		order.date = q.EffectiveDate
	}
	return order
}

func chartQuoteOrder(q domain.QuoteSeriesPoint) currentQuoteOrder {
	order := currentQuoteOrder{source: q.SourceKind, provider: q.SourceKey, binding: q.BindingRevision, quotedAt: q.QuotedAt, createdAt: q.CreatedAt, id: q.ID, revision: q.Revision}
	if q.ObservationKind == string(InstrumentObservationClose) || q.ObservationKind == string(FXObservationDailyReference) {
		order.date = q.EffectiveDate
	} else if q.SourceKind == domain.QuoteSourceProvider {
		order.rawAt, _ = domain.MetalConversionRawQuotedAt(q.ConversionJSON)
	}
	return order
}
