package sqlite

import (
	"context"
	"database/sql"
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

const analysisInstrumentVisible = `NOT EXISTS (SELECT 1 FROM agent_quote_records withdrawn
 WHERE withdrawn.target_type = 'instrument' AND withdrawn.target_quote_id = q.id)`
const analysisFXVisible = `NOT EXISTS (SELECT 1 FROM agent_quote_records withdrawn
 WHERE withdrawn.target_type = 'fx' AND withdrawn.target_quote_id = q.id)`

// LoadAnalysisQuoteEvidence joins stamps by ID and selects only the candidate
// needed from each as-of resolver class. The Go resolver still compares the
// class winners and checks the identity and currency of stamped evidence.
func (r *Repository) LoadAnalysisQuoteEvidence(ctx context.Context, household domain.HouseholdID, read domain.AnalysisQuoteRead) ([]domain.InstrumentQuote, []domain.FXQuote, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, nil, err
	}
	defer tx.Rollback()

	instruments, fx, err := loadAnalysisQuoteEvidence(ctx, tx, household, read)
	if err != nil {
		return nil, nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, nil, err
	}
	return instruments, fx, nil
}

func loadAnalysisQuoteEvidence(ctx context.Context, query queryer, household domain.HouseholdID, read domain.AnalysisQuoteRead) ([]domain.InstrumentQuote, []domain.FXQuote, error) {
	var instruments []domain.InstrumentQuote
	var fx []domain.FXQuote
	seenInstrument := make(map[domain.InstrumentQuoteID]bool)
	seenFX := make(map[domain.FXQuoteID]bool)
	readInstrument := func(statement string, args ...any) error {
		rows, err := query.QueryContext(ctx, statement, args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		quotes, err := scanInstrumentQuotes(rows)
		for _, quote := range quotes {
			if !seenInstrument[quote.ID] {
				seenInstrument[quote.ID] = true
				instruments = append(instruments, quote)
			}
		}
		return err
	}
	readFX := func(statement string, args ...any) error {
		rows, err := query.QueryContext(ctx, statement, args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		quotes, err := scanFXQuotes(rows)
		for _, quote := range quotes {
			if !seenFX[quote.ID] {
				seenFX[quote.ID] = true
				fx = append(fx, quote)
			}
		}
		return err
	}

	const idBatchSize = 900
	for start := 0; start < len(read.InstrumentQuoteIDs); start += idBatchSize {
		clause, args := sqlInArgs(read.InstrumentQuoteIDs[start:min(start+idBatchSize, len(read.InstrumentQuoteIDs))])
		statement := `SELECT ` + marketInstrumentQuoteColumns + ` FROM instrument_quotes q JOIN instruments i ON i.id = q.instrument_id
 WHERE i.household_id = ? AND q.id IN (` + clause + `) AND ` + analysisInstrumentVisible
		if err := readInstrument(statement, append([]any{household.String()}, args...)...); err != nil {
			return nil, nil, err
		}
	}
	for start := 0; start < len(read.FXQuoteIDs); start += idBatchSize {
		clause, args := sqlInArgs(read.FXQuoteIDs[start:min(start+idBatchSize, len(read.FXQuoteIDs))])
		statement := `SELECT ` + marketFXQuoteColumns + ` FROM fx_quotes q
 WHERE q.household_id = ? AND q.id IN (` + clause + `) AND ` + analysisFXVisible
		if err := readFX(statement, append([]any{household.String()}, args...)...); err != nil {
			return nil, nil, err
		}
	}
	// Leave room for a four-column FX request below the old 999-variable limit.
	const requestBatchSize = 225
	for start := 0; start < len(read.InstrumentFallback); start += requestBatchSize {
		chunk := read.InstrumentFallback[start:min(start+requestBatchSize, len(read.InstrumentFallback))]
		args := make([]any, 0, 2*len(chunk)+1)
		for _, request := range chunk {
			args = append(args, request.InstrumentID.String(), instantKey(request.Cutoff))
		}
		args = append(args, household.String())
		values := strings.TrimSuffix(strings.Repeat("(?,?),", len(chunk)), ",")
		if err := readInstrument(analysisInstrumentFallbackSQL(values), args...); err != nil {
			return nil, nil, err
		}
	}
	for start := 0; start < len(read.FXFallback); start += requestBatchSize {
		chunk := read.FXFallback[start:min(start+requestBatchSize, len(read.FXFallback))]
		args := make([]any, 0, 4*len(chunk)+1)
		for _, request := range chunk {
			args = append(args, request.Native.String(), request.Base.String(), string(request.Preference), instantKey(request.Cutoff))
		}
		args = append(args, household.String())
		values := strings.TrimSuffix(strings.Repeat("(?,?,?,?),", len(chunk)), ",")
		if err := readFX(analysisFXFallbackSQL(values), args...); err != nil {
			return nil, nil, err
		}
	}
	return instruments, fx, nil
}

// Rank once per dependency key and resolver class. The order within each
// class mirrors currentQuoteSelection.add and is independent of the cutoff.
// Revisions are local to one provider and binding. Keep each stream's
// winner until Go compares sources, including on repeated cutoff requests.
const analysisCandidateRanks = `
), streams AS (
 SELECT *,
  CASE WHEN kind <> 'daily' AND source_kind = 'provider' THEN lower(trim(source_key)) ELSE '' END AS provider,
  CASE WHEN kind <> 'daily' AND source_kind = 'provider' THEN max(1, COALESCE(binding_revision, 1)) ELSE 0 END AS binding
 FROM candidates
), ranked AS MATERIALIZED (
 SELECT key_id, request_count, id, kind, provider, binding, quoted_at,
 row_number() OVER (PARTITION BY key_id, kind, provider, binding ORDER BY
  CASE WHEN kind = 'daily' THEN effective_date END DESC,
  CASE WHEN kind = 'daily' THEN source_kind = 'agent' END DESC,
  CASE WHEN kind = 'converted' THEN raw_at END DESC,
  CASE WHEN kind <> 'converted' THEN quoted_at END DESC,
  CASE WHEN kind <> 'converted' THEN source_kind = 'agent' END DESC,
  CASE WHEN kind = 'converted' OR provider <> '' THEN revision END DESC,
  created_at DESC, id DESC) AS position
 FROM streams
`

// Each quote is eligible from its quoted instant onwards. As we advance
// through a key's quotes and cutoffs, the smallest rank observed is the
// winner so far. Order quotes before requests at equal instants to preserve
// the inclusive cutoff. A key requested once can use its rank directly.
const analysisCandidateWinners = `
), repeated_classes AS (
 SELECT DISTINCT key_id, kind, provider, binding FROM ranked WHERE request_count > 1
), events(key_id, kind, provider, binding, instant, is_request, position) AS (
 SELECT key_id, kind, provider, binding, quoted_at, 0, position FROM ranked WHERE request_count > 1
 UNION ALL
 SELECT t.key_id, c.kind, c.provider, c.binding, t.cutoff, 1, NULL
 FROM request_times t JOIN repeated_classes c USING (key_id)
), ranked_events AS (
 SELECT key_id, kind, provider, binding, is_request,
 min(position) OVER (
  PARTITION BY key_id, kind, provider, binding ORDER BY instant, is_request ROWS UNBOUNDED PRECEDING
 ) AS position FROM events
), wanted AS (
 SELECT DISTINCT key_id, kind, provider, binding, position FROM ranked_events WHERE is_request = 1 AND position IS NOT NULL
), winners AS (
 SELECT id FROM ranked WHERE request_count = 1 AND position = 1
 UNION
 SELECT r.id FROM ranked r JOIN wanted w USING (key_id, kind, provider, binding, position)
)
`

func analysisInstrumentFallbackSQL(values string) string {
	return `WITH requests(instrument_id, cutoff) AS (VALUES ` + values + `),
 keys AS MATERIALIZED (
  SELECT row_number() OVER () AS key_id, instrument_id, max(cutoff) AS cutoff, count(*) AS request_count
  FROM requests GROUP BY instrument_id
 ), request_times AS (
  SELECT k.key_id, r.cutoff FROM requests r JOIN keys k USING (instrument_id) WHERE k.request_count > 1
 ), eligible AS (
  SELECT k.key_id, k.request_count, q.id, q.source_kind, q.source_key, q.binding_revision, q.effective_date, COALESCE(q.revision, 0) AS revision,
   nestsaldo_instant_key(q.quoted_at) AS quoted_at, nestsaldo_instant_key(q.created_at) AS created_at,
   COALESCE(q.observation_kind, '') AS observation_kind,
   CASE WHEN q.source_kind = 'provider' THEN nestsaldo_metal_raw_key(q.conversion_json) END AS raw_at
  FROM keys k CROSS JOIN instruments i ON i.id = k.instrument_id AND i.household_id = ?
  CROSS JOIN instrument_quotes q ON q.instrument_id = i.id
  WHERE nestsaldo_instant_key(q.quoted_at) <= k.cutoff AND ` + analysisInstrumentVisible + `
), candidates AS (
 SELECT *, CASE WHEN observation_kind = 'close' AND COALESCE(effective_date, '') <> '' THEN 'daily'
                WHEN observation_kind <> 'close' AND raw_at IS NOT NULL THEN 'converted'
                ELSE 'realtime' END AS kind FROM eligible` + analysisCandidateRanks + analysisCandidateWinners + `
 SELECT ` + marketInstrumentQuoteColumns + ` FROM winners CROSS JOIN instrument_quotes q USING (id)`
}

func analysisFXFallbackSQL(values string) string {
	return `WITH requests(native, base, preference, cutoff) AS (VALUES ` + values + `),
 keys AS MATERIALIZED (
  SELECT row_number() OVER () AS key_id, native, base, preference, max(cutoff) AS cutoff, count(*) AS request_count
  FROM requests GROUP BY native, base, preference
 ), request_times AS (
  SELECT k.key_id, r.cutoff FROM requests r JOIN keys k USING (native, base, preference) WHERE k.request_count > 1
 ), directions(key_id, request_count, from_currency, to_currency, preference, cutoff) AS (
  SELECT key_id, request_count, native, base, preference, cutoff FROM keys
  UNION ALL
  SELECT key_id, request_count, base, native, preference, cutoff FROM keys
 ), candidates AS (
 SELECT r.key_id, r.request_count, q.id, q.source_kind, q.source_key, 1 AS binding_revision, q.effective_date, COALESCE(q.revision, 0) AS revision, NULL AS raw_at,
  nestsaldo_instant_key(q.quoted_at) AS quoted_at, nestsaldo_instant_key(q.created_at) AS created_at,
  CASE WHEN q.observation_kind = 'daily_reference' AND COALESCE(q.effective_date, '') <> '' THEN 'daily'
       ELSE 'realtime' END AS kind
 FROM directions r CROSS JOIN fx_quotes q ON q.household_id = ?
  AND q.base_currency = r.from_currency AND q.quote_currency = r.to_currency
 WHERE nestsaldo_instant_key(q.quoted_at) <= r.cutoff
  AND (r.preference = '' OR q.source_kind IN (r.preference, 'agent'))
  AND ` + analysisFXVisible + analysisCandidateRanks + analysisCandidateWinners + `
 SELECT ` + marketFXQuoteColumns + ` FROM winners CROSS JOIN fx_quotes q USING (id)`
}
