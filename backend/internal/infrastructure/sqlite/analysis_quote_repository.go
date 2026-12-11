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

	var instruments []domain.InstrumentQuote
	var fx []domain.FXQuote
	seenInstrument := make(map[domain.InstrumentQuoteID]bool)
	seenFX := make(map[domain.FXQuoteID]bool)
	readInstrument := func(statement string, args ...any) error {
		rows, err := tx.QueryContext(ctx, statement, args...)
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
		rows, err := tx.QueryContext(ctx, statement, args...)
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
	if err := tx.Commit(); err != nil {
		return nil, nil, err
	}
	return instruments, fx, nil
}

// The ordering within each class mirrors currentQuoteSelection.add. One
// DISTINCT ID set per request batch avoids hydrating repeated carry winners.
const analysisCandidateRanks = `
), ranked AS (
 SELECT id, row_number() OVER (PARTITION BY request_id, kind ORDER BY
  CASE WHEN kind = 'daily' THEN effective_date END DESC,
  CASE WHEN kind = 'daily' THEN source_kind = 'agent' END DESC,
  CASE WHEN kind = 'converted' THEN raw_at END DESC,
  CASE WHEN kind = 'converted' THEN revision END DESC,
  CASE WHEN kind <> 'converted' THEN quoted_at END DESC,
  CASE WHEN kind <> 'converted' THEN source_kind = 'agent' END DESC,
  created_at DESC, id DESC) AS position
 FROM candidates
), winners AS (SELECT DISTINCT id FROM ranked WHERE position = 1)
`

func analysisInstrumentFallbackSQL(values string) string {
	return `WITH requests(instrument_id, cutoff) AS (VALUES ` + values + `),
 numbered AS (SELECT row_number() OVER () AS request_id, * FROM requests),
 eligible AS (
  SELECT r.request_id, q.id, q.source_kind, q.effective_date, COALESCE(q.revision, 0) AS revision,
   nestsaldo_instant_key(q.quoted_at) AS quoted_at, nestsaldo_instant_key(q.created_at) AS created_at,
   COALESCE(q.observation_kind, '') AS observation_kind,
   CASE WHEN q.source_kind = 'provider' THEN nestsaldo_metal_raw_key(q.conversion_json) END AS raw_at
  FROM numbered r JOIN instruments i ON i.id = r.instrument_id AND i.household_id = ?
  JOIN instrument_quotes q ON q.instrument_id = i.id
  WHERE nestsaldo_instant_key(q.quoted_at) <= r.cutoff AND ` + analysisInstrumentVisible + `
), candidates AS (
 SELECT *, CASE WHEN observation_kind = 'close' AND COALESCE(effective_date, '') <> '' THEN 'daily'
                WHEN observation_kind <> 'close' AND raw_at IS NOT NULL THEN 'converted'
                ELSE 'realtime' END AS kind FROM eligible` + analysisCandidateRanks + `
 SELECT ` + marketInstrumentQuoteColumns + ` FROM winners JOIN instrument_quotes q USING (id)`
}

func analysisFXFallbackSQL(values string) string {
	return `WITH requests(native, base, preference, cutoff) AS (VALUES ` + values + `),
 numbered AS (SELECT row_number() OVER () AS request_id, * FROM requests),
 directions(request_id, from_currency, to_currency, preference, cutoff) AS (
  SELECT request_id, native, base, preference, cutoff FROM numbered
  UNION ALL
  SELECT request_id, base, native, preference, cutoff FROM numbered
), candidates AS (
 SELECT r.request_id, q.id, q.source_kind, q.effective_date, 0 AS revision, NULL AS raw_at,
  nestsaldo_instant_key(q.quoted_at) AS quoted_at, nestsaldo_instant_key(q.created_at) AS created_at,
  CASE WHEN q.observation_kind = 'daily_reference' AND COALESCE(q.effective_date, '') <> '' THEN 'daily'
       ELSE 'realtime' END AS kind
 FROM directions r CROSS JOIN fx_quotes q ON q.household_id = ?
  AND q.base_currency = r.from_currency AND q.quote_currency = r.to_currency
 WHERE nestsaldo_instant_key(q.quoted_at) <= r.cutoff
  AND (r.preference = '' OR q.source_kind IN (r.preference, 'agent'))
  AND ` + analysisFXVisible + analysisCandidateRanks + `
 SELECT ` + marketFXQuoteColumns + ` FROM winners JOIN fx_quotes q USING (id)`
}
