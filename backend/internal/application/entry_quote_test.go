package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/google/uuid"
)

func TestEntryQuoteFXOnlyFillsTheBlankSideWithExactRounding(t *testing.T) {
	s, ctx, _, clock := newOnboardedService(t, "entry-quote-fx", nil)
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	clock(time.Date(2026, 8, 3, 3, 0, 0, 0, time.UTC))
	if _, err := s.SetFXPreference(ctx, "USD", "JPY", "manual"); err != nil {
		t.Fatal(err)
	}
	quote, err := s.AppendManualFXQuote(ctx, "USD", "JPY", "2.5", "2026-08-01")
	if err != nil {
		t.Fatal(err)
	}
	if quote.QuotedAt.Format(time.RFC3339) != "2026-07-31T16:00:00Z" {
		t.Fatal(quote)
	}
	input := EntryQuoteRequest{Kind: "fx", CurrencyA: "USD", CurrencyB: "JPY", EffectiveLocalDate: "2026-08-03",
		EffectiveLocalTime: "10:00:00", ExpectedQuoteID: quote.ID.String()}
	for _, sample := range []struct{ a, b, side, value, status string }{
		{"1", "", "b", "2", "ready"},
		{"", "1", "a", "0.4", "ready"},
		{"1", "2", "", "", "ready"},
		{"", "", "", "", "ready"},
		{"0", "", "", "", "invalid_amount"},
		{"bad", "2", "", "", "ready"},
	} {
		input.AmountA, input.AmountB = sample.a, sample.b
		result, err := s.EntryQuote(ctx, input)
		if err != nil || result.Status != sample.status || result.FilledSide != sample.side || result.Value != sample.value ||
			result.Quote == nil || result.Quote.ReferenceDate != "2026-08-01" || result.Quote.SourceKind != "manual" {
			t.Fatalf("input=%+v result=%+v err=%v want=%+v", input, result, err, sample)
		}
	}
	input.AmountA, input.AmountB = "1", ""
	if _, err := s.AppendManualFXQuote(ctx, "USD", "JPY", "2.6", "2026-08-02"); err != nil {
		t.Fatal(err)
	}
	if result, err := s.EntryQuote(ctx, input); err != nil || result.Status != "changed" || result.Value != "" || result.Quote.ID == quote.ID.String() {
		t.Fatalf("changed reference applied: %+v %v", result, err)
	}
	input.ExpectedQuoteID, input.CurrencyB = "", "EUR"
	if result, err := s.EntryQuote(ctx, input); err != nil || result.Status != "missing" || result.Quote != nil || result.Value != "" {
		t.Fatalf("missing FX filled a side: %+v %v", result, err)
	}
}

func TestEntryQuoteTradeValidatesUnitAndFreshness(t *testing.T) {
	s, ctx, _, clock := newOnboardedService(t, "entry-quote-trade", nil)
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	clock(time.Date(2026, 8, 3, 3, 0, 0, 0, time.UTC))
	metal, err := s.CreateInstrument(ctx, InstrumentInput{Name: "Synthetic metal", Type: "precious_metal", MetalTemplate: "gold", QuantityUnit: "g", QuoteCurrency: "CNY", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	manual, err := s.AppendManualInstrumentQuote(ctx, metal.ID, "1.005", "2026-08-02", false)
	if err != nil {
		t.Fatal(err)
	}
	input := EntryQuoteRequest{Kind: "trade", InstrumentID: metal.ID.String(), CurrencyB: "CNY", QuantityUnit: "g",
		EffectiveAt: "2026-08-03T02:00:00Z", AmountA: "1"}
	assert := func(input EntryQuoteRequest, status, side, value string) EntryQuoteResult {
		t.Helper()
		result, err := s.EntryQuote(ctx, input)
		if err != nil || result.Status != status || result.FilledSide != side || result.Value != value {
			t.Fatalf("input=%+v result=%+v err=%v, want %s %s %s", input, result, err, status, side, value)
		}
		return result
	}
	if result := assert(input, "ready", "b", "1"); result.Quote == nil || result.Quote.ID != manual.ID.String() || result.Quote.ReferenceDate != "2026-08-02" {
		t.Fatal(result)
	}
	input.AmountA, input.AmountB = "", "1"
	assert(input, "ready", "a", "0.99502488")
	input.QuantityUnit = "troy_oz"
	assert(input, "unit_mismatch", "", "")
	input.QuantityUnit, input.CurrencyB = "g", "USD"
	assert(input, "unit_mismatch", "", "")
	input.CurrencyB, input.EffectiveAt = "CNY", "2026-08-01T11:00:00Z"
	assert(input, "after_entry", "", "")
	input.EffectiveAt = "2026-08-03T05:00:00Z"
	assert(input, "invalid_time", "", "")

	market := "NASDAQ"
	stock, err := s.CreateInstrument(ctx, InstrumentInput{Name: "Synthetic stock", Type: "stock", QuoteCurrency: "CNY", QuoteSource: "agent", MarketCode: market})
	if err != nil {
		t.Fatal(err)
	}
	_, err = s.ImportAgentMarketData(ctx, uuid.NewString(), AgentMarketDataInput{Items: []AgentMarketDataItem{{
		InstrumentID: stock.ID.String(), Kind: "close", Date: "2026-08-01", QuotedAt: "2026-08-01T20:00:00Z", Currency: "CNY", Value: "3",
		SourceTitle: "Synthetic quote",
	}}})
	if err != nil {
		t.Fatal(err)
	}
	input = EntryQuoteRequest{Kind: "trade", InstrumentID: stock.ID.String(), CurrencyB: "CNY", EffectiveAt: "2026-08-03T02:00:00Z", AmountA: "1"}
	if result := assert(input, "stale", "", ""); result.Quote.ReferenceDate != "2026-08-01" || result.Quote.SourceKind != string(domain.QuoteSourceAgent) {
		t.Fatal(result)
	}
	input.EffectiveAt = "2026-08-01T21:00:00Z"
	assert(input, "ready", "b", "3")
}

func TestEntryQuoteRejectsOlderProviderBinding(t *testing.T) {
	s, ctx, bootstrap, clock := newOnboardedService(t, "entry-quote-retarget", nil)
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 8, 3, 3, 0, 0, 0, time.UTC)
	clock(now)
	input := InstrumentInput{Name: "Synthetic provider symbol", Type: "stock", QuoteCurrency: "CNY",
		QuoteSource: "provider", ProviderKey: "yahoo_finance", ProviderSymbol: "QA_OLD"}
	created, err := s.CreateInstrument(ctx, input)
	if err != nil {
		t.Fatal(err)
	}
	old, err := s.repository.Instrument(ctx, bootstrap.Household.ID, created.ID)
	if err != nil {
		t.Fatal(err)
	}
	price, err := domain.ParseUnitPrice("50")
	if err != nil {
		t.Fatal(err)
	}
	observation, err := domain.NewInstrumentQuote(old, domain.InstrumentQuoteInput{UnitPrice: price,
		SourceKind: domain.QuoteSourceProvider, SourceKey: "yahoo_finance", QuotedAt: now.Add(-time.Minute)}, now)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.repository.AppendInstrumentQuote(ctx, observation); err != nil {
		t.Fatal(err)
	}
	request := EntryQuoteRequest{Kind: "trade", InstrumentID: created.ID.String(), CurrencyB: "CNY",
		EffectiveAt: now.Format(time.RFC3339), AmountA: "2"}
	if result, err := s.EntryQuote(ctx, request); err != nil || result.Value != "100" {
		t.Fatalf("original provider quote: %+v %v", result, err)
	}
	clock(now.Add(time.Second))
	input.ProviderSymbol = "QA_NEW"
	updated, err := s.UpdateInstrument(ctx, created.ID, input)
	if err != nil {
		t.Fatal(err)
	}
	if result, err := s.EntryQuote(ctx, request); err != nil || result.Status != "reference_mismatch" || result.Value != "" {
		t.Fatalf("previous provider symbol filled a draft: %+v %v", result, err)
	}
	now = now.Add(3 * time.Second)
	clock(now)
	observation, err = domain.NewInstrumentQuote(updated, domain.InstrumentQuoteInput{UnitPrice: price,
		SourceKind: domain.QuoteSourceProvider, SourceKey: "yahoo_finance", QuotedAt: now.Add(-time.Second)}, now)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.repository.AppendInstrumentQuote(ctx, observation); err != nil {
		t.Fatal(err)
	}
	request.EffectiveAt = now.Format(time.RFC3339)
	if result, err := s.EntryQuote(ctx, request); err != nil || result.Value != "100" {
		t.Fatalf("later provider quote: %+v %v", result, err)
	}

}
