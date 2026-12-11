package sqlite

import (
	"context"
	"database/sql"
	"slices"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

type analysisOpeningRead struct {
	portfolio       domain.PortfolioSnapshot
	marketDate      string
	priceDescending bool
}

func (r *Repository) LoadAnalysisOpeningEvidence(ctx context.Context, portfolio domain.PortfolioSnapshot, cutoff time.Time, marketDate string, priceDescending bool) (domain.HistoricalSnapshotBatch, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	defer tx.Rollback()
	batch, err := loadHistoricalSnapshotBatchQueryOptions(ctx, tx, portfolio.Household.ID, cutoff, false, false, false, false, false, &analysisOpeningRead{portfolio, marketDate, priceDescending})
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	if err := tx.Commit(); err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	return batch, nil
}

type openingMarketScope struct {
	instrumentIDs, currencies, fxTargets string // JSON arrays for json_each
	base                                 string
	marketDate, priceSince, fxSince      string
	hasInstruments, hasFX                bool
	closures                             []domain.InstrumentClosure
}

func newOpeningMarketScope(portfolio domain.PortfolioSnapshot, origin domain.HistoryOriginData, marketDate string) (openingMarketScope, error) {
	holdings := make(map[domain.HoldingID]domain.InstrumentID, len(portfolio.Holdings))
	for _, holding := range portfolio.Holdings {
		holdings[holding.ID] = holding.InstrumentID
	}
	instruments := make(map[domain.InstrumentID]bool)
	currencies := make(map[domain.CurrencyCode]bool)
	for _, component := range origin.Components {
		if component.Kind == domain.HistoryOriginHoldingQuantity && component.HoldingID != nil && component.Quantity != nil && !component.Quantity.IsZero() {
			if instrument := holdings[*component.HoldingID]; instrument != "" {
				instruments[instrument] = true
			}
		}
		if component.Amount != nil && !component.Amount.IsZero() {
			currencies[component.Amount.Currency()] = true
		}
	}
	var ids, native, targets []string
	for _, instrument := range portfolio.Instruments {
		if instruments[instrument.ID] {
			ids = append(ids, instrument.ID.String())
			currencies[instrument.QuoteCurrency] = true
		}
	}
	base := portfolio.Household.BaseCurrency
	delete(currencies, base)
	for currency := range currencies {
		native = append(native, currency.String())
	}
	slices.Sort(native)
	for _, currency := range native {
		targets = append(targets, currency+"/"+base.String(), base.String()+"/"+currency)
	}
	scope := openingMarketScope{base: base.String(), marketDate: marketDate, hasInstruments: len(ids) != 0, hasFX: len(native) != 0}
	for _, closure := range portfolio.InstrumentClosures {
		if instruments[closure.InstrumentID] {
			scope.closures = append(scope.closures, closure)
		}
	}
	for _, entry := range []struct {
		values []string
		out    *string
	}{{ids, &scope.instrumentIDs}, {native, &scope.currencies}, {targets, &scope.fxTargets}} {
		encoded, err := jsoncodec.Marshal(entry.values)
		if err != nil {
			return scope, err
		}
		*entry.out = string(encoded)
	}
	return scope, nil
}

// Manual observations use their value-effective instant, including legacy
// rows that only have QuotedAt. Provider closes use the historical market
// date, even when the recorded timestamp belongs to a later revision.
const openingManualAt = `COALESCE(NULLIF(nestsaldo_instant_key(q.value_effective_at), '0001-01-01T00:00:00.000000000Z'), nestsaldo_instant_key(q.quoted_at))`

func (s openingMarketScope) loadQuotes(ctx context.Context, query queryer, household domain.HouseholdID, cutoff time.Time, priceDescending bool) ([]domain.InstrumentQuote, []domain.FXQuote, error) {
	var prices []domain.InstrumentQuote
	var fx []domain.FXQuote
	if s.hasInstruments {
		order := " ORDER BY q.instrument_id,q.quoted_at,q.created_at,q.id"
		if priceDescending {
			order = " ORDER BY q.instrument_id,q.quoted_at DESC,q.created_at DESC,q.id DESC"
		}
		rows, err := query.QueryContext(ctx, `SELECT `+marketInstrumentQuoteColumns+` FROM instrument_quotes q
 JOIN instruments i ON i.id=q.instrument_id
 WHERE i.household_id=?1 AND q.instrument_id IN (SELECT value FROM json_each(?2))
 AND (q.source_kind='manual' AND COALESCE(q.observation_kind,'') IN ('','manual') AND `+openingManualAt+` <= ?3
 OR q.source_kind='provider' AND q.observation_kind='close' AND trim(q.effective_date) <= ?4
 OR q.source_kind='agent' AND q.observation_kind='close')
 AND `+analysisInstrumentVisible+order,
			household.String(), s.instrumentIDs, instantKey(cutoff), s.marketDate)
		if err != nil {
			return nil, nil, err
		}
		prices, err = scanInstrumentQuotes(rows)
		rows.Close()
		if err != nil {
			return nil, nil, err
		}
	}
	if s.hasFX {
		rows, err := query.QueryContext(ctx, `WITH currencies AS (SELECT value FROM json_each(?2)),
 pairs(base, quote) AS (SELECT ?3,value FROM currencies UNION ALL SELECT value,?3 FROM currencies)
 SELECT `+marketFXQuoteColumns+` FROM pairs p CROSS JOIN fx_quotes q ON q.household_id=?1 AND q.base_currency=p.base AND q.quote_currency=p.quote
 WHERE (q.source_kind='manual' AND COALESCE(q.observation_kind,'') IN ('','manual') AND `+openingManualAt+` <= ?4
 OR q.source_kind IN ('provider','agent') AND q.observation_kind='daily_reference' AND trim(q.effective_date) <= ?5)
 AND `+analysisFXVisible+` ORDER BY q.base_currency,q.quote_currency,q.quoted_at DESC,q.created_at DESC,q.id DESC`,
			household.String(), s.currencies, s.base, instantKey(cutoff), s.marketDate)
		if err != nil {
			return nil, nil, err
		}
		fx, err = scanFXQuotes(rows)
		rows.Close()
		if err != nil {
			return nil, nil, err
		}
	}
	return prices, fx, nil
}

func (s *openingMarketScope) setCoverageStart(prices []domain.InstrumentQuote, rates []domain.FXQuote) {
	for _, price := range prices {
		date := strings.TrimSpace(price.EffectiveDate)
		if price.SourceKind != domain.QuoteSourceManual && date != "" && date <= s.marketDate && (s.priceSince == "" || date < s.priceSince) {
			s.priceSince = date
		}
	}
	for _, rate := range rates {
		date := strings.TrimSpace(rate.EffectiveDate)
		if rate.SourceKind != domain.QuoteSourceManual && date != "" && date <= s.marketDate && (s.fxSince == "" || date < s.fxSince) {
			s.fxSince = date
		}
	}
}
