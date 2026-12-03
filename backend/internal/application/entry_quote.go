package application

import (
	"context"
	"math/big"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
)

type EntryQuoteRequest struct {
	Kind               string `json:"kind"`
	CurrencyA          string `json:"currencyA,omitempty"`
	CurrencyB          string `json:"currencyB,omitempty"`
	InstrumentID       string `json:"instrumentId,omitempty"`
	QuantityUnit       string `json:"quantityUnit,omitempty"`
	EffectiveAt        string `json:"effectiveAt,omitempty"`
	EffectiveLocalDate string `json:"effectiveLocalDate,omitempty"`
	EffectiveLocalTime string `json:"effectiveLocalTime,omitempty"`
	AmountA            string `json:"amountA,omitempty"`
	AmountB            string `json:"amountB,omitempty"`
	ExpectedQuoteID    string `json:"expectedQuoteId,omitempty"`
}

type EntryQuoteEvidence struct {
	ID            string `json:"id"`
	Value         string `json:"value"`
	BaseCurrency  string `json:"baseCurrency,omitempty"`
	QuoteCurrency string `json:"quoteCurrency"`
	QuantityUnit  string `json:"quantityUnit,omitempty"`
	SourceKind    string `json:"sourceKind"`
	SourceKey     string `json:"sourceKey"`
	ReferenceDate string `json:"referenceDate"`
	Delayed       bool   `json:"delayed"`
}

type EntryQuoteResult struct {
	Status     string              `json:"status"`
	Quote      *EntryQuoteEvidence `json:"quote,omitempty"`
	FilledSide string              `json:"filledSide,omitempty"`
	Value      string              `json:"value,omitempty"`
}

// EntryQuote only suggests a missing draft amount. It never refreshes a
// provider, writes a quote, or submits a ledger command.
func (s *Service) EntryQuote(ctx context.Context, input EntryQuoteRequest) (EntryQuoteResult, error) {
	location, err := s.seriesLocation(ctx)
	if err != nil {
		return EntryQuoteResult{}, err
	}
	at, err := entryQuoteInstant(input, location)
	if err != nil || at.After(s.clock()) {
		return EntryQuoteResult{Status: "invalid_time"}, nil
	}
	switch input.Kind {
	case "fx":
		return s.entryFXQuote(ctx, input, at, location)
	case "trade":
		return s.entryTradeQuote(ctx, input, at, location)
	default:
		return EntryQuoteResult{}, &domain.Error{Code: domain.ErrValidation, Field: "kind", Message: "expected fx or trade"}
	}
}

func entryQuoteInstant(input EntryQuoteRequest, location *time.Location) (time.Time, error) {
	if input.EffectiveLocalDate != "" || input.EffectiveLocalTime != "" {
		return domain.ResolveLocalDateTime(input.EffectiveLocalDate, input.EffectiveLocalTime, location.String())
	}
	return time.Parse(time.RFC3339Nano, input.EffectiveAt)
}

func (s *Service) entryQuoteStatus(evidence *EntryQuoteEvidence, source domain.QuoteSourceKind, effectiveAt, quotedAt, entryAt time.Time, expected string) EntryQuoteResult {
	result := EntryQuoteResult{Quote: evidence, Status: "ready"}
	if effectiveAt.IsZero() {
		effectiveAt = quotedAt
	}
	switch {
	case quotedAt.IsZero() || effectiveAt.IsZero():
		result.Status = "missing"
	case !domain.ObservationEligible(effectiveAt, entryAt) || !domain.ObservationEligible(quotedAt, entryAt):
		result.Status = "after_entry"
	default:
		switch domain.QuoteFreshness(source, evidence.Delayed, quotedAt, entryAt, s.QuoteCacheTTL()) {
		case domain.FreshnessStale:
			result.Status = "stale"
		case domain.FreshnessUnavailable:
			result.Status = "missing"
		}
	}
	if result.Status == "ready" && expected != "" && expected != evidence.ID {
		result.Status = "changed"
	}
	return result
}

func (s *Service) entryFXQuote(ctx context.Context, input EntryQuoteRequest, at time.Time, location *time.Location) (EntryQuoteResult, error) {
	a, err := domain.ParseSupportedCurrency(input.CurrencyA)
	if err != nil {
		return EntryQuoteResult{}, err
	}
	b, err := domain.ParseSupportedCurrency(input.CurrencyB)
	if err != nil {
		return EntryQuoteResult{}, err
	}
	quote, err := s.CurrentFXQuote(ctx, a, b)
	if err != nil {
		return EntryQuoteResult{}, err
	}
	if quote == nil {
		return EntryQuoteResult{Status: "missing"}, nil
	}
	evidence := newEntryQuoteEvidence(quote.ID.String(), quote.Rate.Canonical(), quote.QuoteCurrency, quote.SourceKind, quote.SourceKey, quote.EffectiveDate,
		quote.ValueEffectiveAt, quote.QuotedAt, quote.Delayed, location)
	evidence.BaseCurrency = quote.BaseCurrency.String()
	result := s.entryQuoteStatus(evidence, quote.SourceKind, quote.ValueEffectiveAt, quote.QuotedAt, at, input.ExpectedQuoteID)
	if result.Status != "ready" {
		return result, nil
	}
	side := entryFillSide(input)
	if side == "" {
		return result, nil
	}
	from, to, raw := a, b, input.AmountA
	if side == "a" {
		from, to, raw = b, a, input.AmountB
	}
	amount, err := domain.ParseMoney(raw, from)
	if err != nil || amount.IsZero() {
		result.Status = "invalid_amount"
		return result, nil
	}
	exact, err := domain.ConvertFXAmountExact(amount.Amount(), from, to, *quote)
	if err != nil {
		result.Status = "out_of_range"
		return result, nil
	}
	return fillEntryMoney(result, side, exact, to), nil
}

func (s *Service) entryTradeQuote(ctx context.Context, input EntryQuoteRequest, at time.Time, location *time.Location) (EntryQuoteResult, error) {
	id, err := domain.ParseInstrumentID(input.InstrumentID)
	if err != nil {
		return EntryQuoteResult{}, err
	}
	household, err := s.requireHousehold(ctx)
	if err != nil {
		return EntryQuoteResult{}, err
	}
	instrument, err := s.repository.Instrument(ctx, household.ID, id)
	if err != nil {
		return EntryQuoteResult{}, err
	}
	if instrument.ArchivedAt != nil || input.CurrencyB != instrument.QuoteCurrency.String() || input.QuantityUnit != instrument.QuantityUnit {
		return EntryQuoteResult{Status: "unit_mismatch"}, nil
	}
	quote, err := s.CurrentInstrumentQuote(ctx, id)
	if err != nil {
		return EntryQuoteResult{}, err
	}
	if quote == nil {
		return EntryQuoteResult{Status: "missing"}, nil
	}
	evidence := newEntryQuoteEvidence(quote.ID.String(), quote.UnitPrice.Canonical(), quote.Currency, quote.SourceKind, quote.SourceKey, quote.EffectiveDate,
		quote.ValueEffectiveAt, quote.QuotedAt, quote.Delayed, location)
	evidence.QuantityUnit = instrument.QuantityUnit
	if quote.Currency != instrument.QuoteCurrency || quote.InstrumentID != id {
		return EntryQuoteResult{Status: "unit_mismatch", Quote: evidence}, nil
	}
	if !entryQuoteMatchesBinding(instrument, *quote) {
		return EntryQuoteResult{Status: "reference_mismatch", Quote: evidence}, nil
	}
	unit := rationalFromDecimal(quote.UnitPrice.Decimal())
	if unit.Sign() <= 0 {
		return EntryQuoteResult{Status: "missing"}, nil
	}
	effectiveAt := quote.ValueEffectiveAt
	if effectiveAt.IsZero() {
		effectiveAt = quote.QuotedAt
	}
	freshnessAt := quote.QuotedAt
	if quote.ConversionJSON != "" && instrument.UsesMetalConversion() {
		var converted metalConversionEvidence
		if jsoncodec.Unmarshal([]byte(quote.ConversionJSON), &converted) != nil ||
			converted.Unit != instrument.QuantityUnit || converted.Currency != instrument.QuoteCurrency.String() {
			return EntryQuoteResult{Status: "unit_mismatch", Quote: evidence}, nil
		}
		if !converted.RawQuotedAt.IsZero() && converted.RawQuotedAt.Before(freshnessAt) {
			freshnessAt = converted.RawQuotedAt
		}
		if converted.FXQuotedAt != nil && converted.FXQuotedAt.Before(freshnessAt) {
			freshnessAt = *converted.FXQuotedAt
		}
	}
	result := s.entryQuoteStatus(evidence, quote.SourceKind, effectiveAt, freshnessAt, at, input.ExpectedQuoteID)
	if result.Status != "ready" {
		return result, nil
	}
	side := entryFillSide(input)
	if side == "" {
		return result, nil
	}
	if side == "b" {
		quantity, err := domain.ParseQuantity(input.AmountA)
		if err != nil || quantity.IsZero() {
			result.Status = "invalid_amount"
			return result, nil
		}
		exact := new(big.Rat).Mul(rationalFromDecimal(quantity.Decimal()), unit)
		return fillEntryMoney(result, side, exact, quote.Currency), nil
	}
	gross, err := domain.ParseMoney(input.AmountB, quote.Currency)
	if err != nil || gross.IsZero() {
		result.Status = "invalid_amount"
		return result, nil
	}
	exact := new(big.Rat).Quo(rationalFromDecimal(gross.Amount()), unit)
	value, err := domain.NewQuantity(decimalAtScale(exact, 8))
	if err != nil || value.IsZero() {
		result.Status = "out_of_range"
		return result, nil
	}
	result.FilledSide, result.Value = side, value.Canonical()
	return result, nil
}

func entryQuoteMatchesBinding(instrument domain.Instrument, quote domain.InstrumentQuote) bool {
	revision := instrument.ProviderBindingRevision
	if quote.BindingRevision > 0 && revision > 0 && quote.BindingRevision != revision {
		return false
	}
	if quote.SourceKind != domain.QuoteSourceProvider {
		return true
	}
	if instrument.ProviderKey == nil || !strings.EqualFold(strings.TrimSpace(*instrument.ProviderKey), strings.TrimSpace(quote.SourceKey)) {
		return false
	}
	// Older realtime observations lack a binding revision. Once the symbol
	// changes, only observations captured after the new binding can be used.
	return quote.BindingRevision > 0 || revision <= 1 ||
		(!instrument.ProviderBindingEffectiveFrom.IsZero() &&
			!quote.CreatedAt.Before(instrument.ProviderBindingEffectiveFrom) &&
			!quote.QuotedAt.Before(instrument.ProviderBindingEffectiveFrom))
}

func newEntryQuoteEvidence(id, value string, currency domain.CurrencyCode, source domain.QuoteSourceKind, key, date string,
	effectiveAt, quotedAt time.Time, delayed bool, location *time.Location) *EntryQuoteEvidence {
	evidence := &domain.QuoteEvidenceView{EffectiveDate: date, ValueEffectiveAt: effectiveAt, QuotedAt: quotedAt}
	return &EntryQuoteEvidence{ID: id, Value: value, QuoteCurrency: currency.String(), SourceKind: string(source), SourceKey: key,
		ReferenceDate: valuationEvidenceDate(evidence, location), Delayed: delayed}
}

func entryFillSide(input EntryQuoteRequest) string {
	if input.AmountA == "" && input.AmountB != "" {
		return "a"
	}
	if input.AmountB == "" && input.AmountA != "" {
		return "b"
	}
	return ""
}

func fillEntryMoney(result EntryQuoteResult, side string, exact *big.Rat, currency domain.CurrencyCode) EntryQuoteResult {
	if err := domain.CheckExactUnsignedMoneyRange(exact); err != nil {
		result.Status = "out_of_range"
		return result
	}
	value, err := domain.NewMoney(decimalAtScale(exact, domain.CurrencyFractionDigits(currency)), currency)
	if err != nil || value.IsZero() {
		result.Status = "out_of_range"
		return result
	}
	result.FilledSide, result.Value = side, value.CanonicalAmount()
	return result
}
