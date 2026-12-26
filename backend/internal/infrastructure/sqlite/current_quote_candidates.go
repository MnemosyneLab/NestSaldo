package sqlite

import "github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"

// Keep separate daily, realtime and converted candidates. Cutting everything
// down to one timestamp per source discards data needed to resolve overlays.
func currentQuoteCandidateColumns(kind string) string {
	dailyKind := "close"
	if kind == "fx" {
		dailyKind = "daily_reference"
	}
	daily := `q.observation_kind = '` + dailyKind + `' AND COALESCE(q.effective_date, '') <> ''`
	raw := `''`
	if kind == "instrument" {
		raw = metalRawQuoteKeySQL("q")
	}
	converted := `q.source_kind = 'provider' AND (` + raw + `) <> '' AND NOT (` + daily + `)`
	group := `CASE WHEN ` + converted + ` THEN ` + raw + ` ELSE '' END`
	if kind == "fx" {
		// Valuation chooses the configured FX provider after the snapshot read.
		group = `CASE WHEN q.source_kind = 'provider' THEN lower(trim(q.source_key)) ELSE '' END`
	}
	return `CASE WHEN ` + daily + ` THEN 'daily' WHEN ` + converted + ` THEN 'converted' ELSE 'latest' END AS selection_kind,
		` + group + ` AS selection_group,
		CASE WHEN ` + daily + ` THEN q.effective_date WHEN ` + converted + ` THEN '' ELSE q.quoted_at END AS selection_at,
		CASE WHEN ` + daily + ` THEN q.quoted_at ELSE '' END AS selection_tie_at,
		CASE WHEN q.source_kind = 'provider' AND NOT (` + daily + `) THEN q.revision ELSE 0 END AS selection_revision`
}

// CASE protects malformed or empty conversion JSON from json_extract.
func metalRawQuoteKeySQL(alias string) string {
	return `CASE WHEN json_valid(` + alias + `.conversion_json) THEN CASE WHEN json_extract(` + alias + `.conversion_json, '$.policy') = '` + domain.MetalConversionPolicy + `' THEN COALESCE(json_extract(` + alias + `.conversion_json, '$.rawQuotedAt'), '') ELSE '' END ELSE '' END`
}

// Rank only the eligible candidate keys. Fetch the full payload after choosing each winner.
const currentQuoteCandidateOrder = `selection_at DESC, selection_tie_at DESC, selection_revision DESC, created_at DESC, id DESC`
