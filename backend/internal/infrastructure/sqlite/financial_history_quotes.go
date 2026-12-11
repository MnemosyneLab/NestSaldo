package sqlite

import (
	"context"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

// Manual and provider series have distinct as-of orders. Retain a carry
// per resolver class and route at each endpoint, plus intervening facts for
// daily replay. Agent series retain their full candidates because Go uses
// the whole set to infer closures and to compare sources in legacy order.
// Keep the legacy row order when handing candidates to that resolver.
func loadFinancialHistoryQuotes(ctx context.Context, query queryer, portfolio domain.PortfolioSnapshot, ids []domain.AccountID, read domain.FinancialHistoryRead) ([]domain.InstrumentQuote, []domain.FXQuote, error) {
	household := portfolio.Household.ID
	if read.FullQuoteHistory {
		prices, err := listAllInstrumentQuotesQuery(ctx, query, household, read.LastClose)
		if err != nil {
			return nil, nil, err
		}
		rates, err := listAllFXQuotesQuery(ctx, query, household, read.LastClose)
		return prices, rates, err
	}
	// Only retained holdings can produce an instrument valuation. Historical
	// activities still retain both transfer endpoints and all quantity effects.
	selected := make(map[domain.AccountID]bool, len(ids))
	for _, id := range ids {
		selected[id] = true
	}
	instrumentSet := make(map[domain.InstrumentID]bool)
	var instruments []string
	for _, h := range portfolio.Holdings {
		if (len(ids) == 0 || selected[h.AccountID]) && !instrumentSet[h.InstrumentID] {
			instrumentSet[h.InstrumentID] = true
			instruments = append(instruments, h.InstrumentID.String())
		}
	}
	var prices []domain.InstrumentQuote
	if len(instruments) > 0 {
		encoded, err := jsoncodec.Marshal(instruments)
		if err != nil {
			return nil, nil, err
		}
		statement := `WITH candidates AS MATERIALIZED (
 SELECT q.id,q.instrument_id || '/' || q.currency AS series,q.instrument_id AS source_group,
 q.source_kind,q.observation_kind,` + openingManualAt + ` AS effective_at,
 nestsaldo_instant_key(q.created_at) AS created_at,COALESCE(q.revision,0) AS revision,
 q.effective_date AS market_date,nestsaldo_instant_key(q.value_effective_at) AS provider_at,
 lower(trim(q.source_key)) AS provider_key,q.binding_revision AS binding,
 trim(q.price_basis) AS price_basis,trim(q.source_policy_version) AS policy,trim(q.timestamp_basis) AS timestamp_basis
 FROM instrument_quotes q JOIN instruments i ON i.id=q.instrument_id
 WHERE i.household_id=?1 AND i.id IN (SELECT value FROM json_each(?5)) AND ` + analysisInstrumentVisible + `
 )` + boundedFinancialQuoteIDs + ` SELECT ` + marketInstrumentQuoteColumns + `
 FROM wanted w JOIN instrument_quotes q ON q.id=w.id ORDER BY q.instrument_id,q.quoted_at,q.created_at,q.id`
		rows, err := query.QueryContext(ctx, statement, household.String(), instantKey(read.FirstClose), instantKey(read.LastClose), read.VerifySnapshots, string(encoded), read.FirstDate, read.LastDate)
		if err != nil {
			return nil, nil, err
		}
		prices, err = scanInstrumentQuotes(rows)
		rows.Close()
		if err != nil {
			return nil, nil, err
		}
	}
	// Historical holdings and non-investment balances both convert straight
	// to the household base. Rank both directions together as the Go resolver does.
	statement := `WITH candidates AS MATERIALIZED (
 SELECT q.id,CASE WHEN q.base_currency=?5 THEN q.quote_currency ELSE q.base_currency END AS series,
 CASE WHEN q.base_currency=?5 THEN q.quote_currency ELSE q.base_currency END AS source_group,
 q.source_kind,q.observation_kind,` + openingManualAt + ` AS effective_at,
 nestsaldo_instant_key(q.created_at) AS created_at,COALESCE(q.revision,0) AS revision,
 q.effective_date AS market_date,` + openingManualAt + ` AS provider_at,
 lower(trim(q.source_key)) AS provider_key,NULL AS binding,
 NULL AS price_basis,trim(q.source_policy_version) AS policy,trim(q.timestamp_basis) AS timestamp_basis
 FROM fx_quotes q WHERE q.household_id=?1 AND (q.base_currency=?5 OR q.quote_currency=?5) AND ` + analysisFXVisible + `
 )` + boundedFinancialQuoteIDs + ` SELECT ` + marketFXQuoteColumns + `
 FROM wanted w JOIN fx_quotes q ON q.id=w.id ORDER BY q.base_currency,q.quote_currency,q.quoted_at,q.created_at,q.id`
	rows, err := query.QueryContext(ctx, statement, household.String(), instantKey(read.FirstClose), instantKey(read.LastClose), read.VerifySnapshots, portfolio.Household.BaseCurrency.String(), read.FirstDate, read.LastDate)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()
	rates, err := scanFXQuotes(rows)
	return prices, rates, err
}

// Preserve provider quality variants until the Go resolver applies the
// provider-specific policy. Partitions include the binding and normalized
// source key so a backdated equivalent route can still be selected.
const boundedFinancialQuoteIDs = `,
 full_series AS MATERIALIZED (
  SELECT DISTINCT source_group FROM candidates WHERE source_kind='agent'
  OR (source_kind='provider' AND market_date<>'' AND market_date NOT GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]')
 ),
 manual AS MATERIALIZED (
  SELECT * FROM candidates WHERE source_kind='manual' AND COALESCE(observation_kind,'') IN ('','manual')
  AND effective_at > '0001-01-01T00:00:00.000000000Z' AND effective_at <= ?3
  AND source_group NOT IN (SELECT source_group FROM full_series)
 ), provider AS MATERIALIZED (
  SELECT * FROM candidates WHERE source_kind='provider' AND observation_kind IN ('close','daily_reference')
  AND provider_at > '0001-01-01T00:00:00.000000000Z' AND trim(market_date)<>'' AND trim(market_date)<=?7
  AND source_group NOT IN (SELECT source_group FROM full_series)
 ), closes(at,day) AS (SELECT ?2,?6 UNION SELECT ?3,?7 WHERE NOT ?4),
 manual_carry AS (
  SELECT id,row_number() OVER (PARTITION BY at,series ORDER BY effective_at DESC,created_at DESC,revision DESC,id DESC) AS rank
  FROM closes JOIN manual ON effective_at<=at
 ), provider_carry AS (
  SELECT id,row_number() OVER (PARTITION BY day,series,provider_key,binding,price_basis,policy,timestamp_basis,observation_kind
  ORDER BY market_date DESC,revision DESC,created_at DESC,id DESC) AS rank
  FROM closes JOIN provider ON trim(market_date)<=day
 ), wanted AS (
  SELECT id FROM candidates WHERE source_group IN (SELECT source_group FROM full_series)
  UNION ALL SELECT id FROM manual WHERE ?4 AND effective_at>?2
  UNION ALL SELECT id FROM provider WHERE ?4 AND trim(market_date)>?6
  UNION SELECT id FROM manual_carry WHERE rank=1
  UNION SELECT id FROM provider_carry WHERE rank=1
 )`

// Reuse any stamped facts selected for replay. Fetch other stamps by ID and
// bounded event/fallback evidence through the same transaction.
func loadFinancialAnalysisQuoteEvidence(ctx context.Context, query queryer, batch domain.HistoricalSnapshotBatch, read domain.AnalysisQuoteRead) ([]domain.InstrumentQuote, []domain.FXQuote, error) {
	prices, priceIDs, havePrices := retainedAnalysisQuoteIDs(batch.InstrumentQuoteFacts, read.InstrumentQuoteIDs, func(q domain.InstrumentQuote) string { return q.ID.String() })
	rates, rateIDs, haveRates := retainedAnalysisQuoteIDs(batch.FXQuoteFacts, read.FXQuoteIDs, func(q domain.FXQuote) string { return q.ID.String() })
	read.InstrumentQuoteIDs, read.FXQuoteIDs = priceIDs, rateIDs
	morePrices, moreRates, err := loadAnalysisQuoteEvidence(ctx, query, batch.Origin.HouseholdID, read)
	if err != nil {
		return nil, nil, err
	}
	for _, price := range morePrices {
		if !havePrices[price.ID.String()] {
			prices = append(prices, price)
		}
	}
	for _, rate := range moreRates {
		if !haveRates[rate.ID.String()] {
			rates = append(rates, rate)
		}
	}
	return prices, rates, nil
}

func retainedAnalysisQuoteIDs[T any](quotes []T, ids []string, idOf func(T) string) (retained []T, missing []string, found map[string]bool) {
	wanted := make(map[string]bool, len(ids))
	for _, id := range ids {
		wanted[id] = true
	}
	found = make(map[string]bool)
	for _, quote := range quotes {
		id := idOf(quote)
		if wanted[id] {
			retained = append(retained, quote)
			found[id] = true
		}
	}
	missing = slices.DeleteFunc(ids, func(id string) bool { return found[id] })
	return retained, missing, found
}
