package application

import (
	"bytes"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

type analysisReadCount struct{ Queries, Rows int64 }

var analysisSourceTable = regexp.MustCompile("(?i)\\bFROM\\s+([a-z_]+)")

// Attribute each query's materialized rows to its main read source. Joins,
// subqueries, CTEs and aggregate row counts are not physical scan counts.
func analysisReadCounts(stats reviewSQLSnapshot) map[string]analysisReadCount {
	counts := make(map[string]analysisReadCount)
	for _, statement := range stats.statements {
		if statement.queries == 0 {
			continue
		}
		sql := strings.ToLower(statement.query)
		source := ""
	readSource:
		for _, match := range analysisSourceTable.FindAllStringSubmatch(sql, -1) {
			if source == "" {
				source = match[1]
			}
			switch match[1] {
			case "instrument_quotes", "fx_quotes", "activities", "activity_effects":
				source = match[1]
				break readSource
			}
		}
		// The FX fallback's output is joined to the selected FX quote IDs.
		if strings.Contains(sql, "winners join fx_quotes") {
			source = "fx_quotes"
		}
		if source == "" {
			source = "other"
		}
		total := counts[source]
		total.Queries += statement.queries
		total.Rows += statement.rows
		counts[source] = total
	}
	return counts
}

func TestAnalysisReadGrowthOutsideWindow(t *testing.T) {
	fixture := newReviewPerfFixture(t, reviewPerfConfig{Accounts: 2, Instruments: 5, Holdings: 4, Rules: 1,
		HistoryDays: 45, Quotes: 225, CashActivities: 1})
	ctx := t.Context()
	from := fixture.start.AddDate(0, 0, 15).Format(time.DateOnly)
	to := fixture.now.AddDate(0, 0, -1).Format(time.DateOnly)
	for _, statement := range []string{
		`UPDATE instrument_quotes SET source_policy_version='synthetic-agent-close' WHERE source_kind='agent'`,
		`UPDATE fx_quotes SET observation_kind='manual'`,
	} {
		if _, err := fixture.db.SQL.ExecContext(ctx, statement); err != nil {
			t.Fatal(err)
		}
	}
	if err := fixture.service.ensureClosedDaySnapshots(ctx, fixture.start.Format(time.DateOnly), to); err != nil {
		t.Fatal(err)
	}
	grown := cloneReviewPerfFixture(t, fixture)
	const numbers = `WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<3000) `
	// These additions precede the requested window and cannot replace a
	// closing stamp or any existing event FX dependency.
	for _, statement := range []struct {
		query string
		args  []any
	}{
		{numbers + `INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,quoted_at,created_at)
 SELECT printf('00000000-0000-4000-8010-%012x',x),?,'17','SGD','manual','seed','2025-10-18T05:00:00Z','2025-10-18T05:00:00Z' FROM n`,
			[]any{fixture.instruments[4].ID.String()}},
		{numbers + `INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at)
 SELECT printf('00000000-0000-4000-8011-%012x',x),?,'EUR','USD','2','manual','seed','2025-10-18T05:00:00Z','2025-10-18T05:00:00Z' FROM n`,
			[]any{fixture.householdID.String()}},
		{numbers + `INSERT INTO activities(id,household_id,kind,reason,effective_at,effective_local_date,created_at)
 SELECT printf('00000000-0000-4000-8012-%012x',x),?,'value_update','other','2025-10-18T13:00:00+08:00','2025-10-18','2025-10-18T05:00:00Z' FROM n`,
			[]any{fixture.householdID.String()}},
		{numbers + `INSERT INTO activity_effects(id,activity_id,sequence,role,direction,target,classification,account_id,amount,currency)
 SELECT printf('00000000-0000-4000-8013-%012x',x),printf('00000000-0000-4000-8012-%012x',x),1,
 'observation','added','account_cash','adjustment',(SELECT id FROM accounts WHERE name='Synthetic cash observations'),'0','CNY' FROM n`, nil},
	} {
		if _, err := grown.db.SQL.ExecContext(ctx, statement.query, statement.args...); err != nil {
			t.Fatal(err)
		}
	}
	query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, Basis: domain.ReturnBasisInvestment,
		From: domain.LocalDate(from), To: domain.LocalDate(to), Valuation: domain.ValuationBase, IncludeCash: true}
	var before []byte
	var baseCounts map[string]analysisReadCount
	for _, run := range []reviewFullPipelineFixture{fixture, grown} {
		metrics := enableReviewSQLMetrics(t, run)
		asset, err := run.service.NativeAssetChange(ctx, query)
		if err != nil {
			t.Fatal(err)
		}
		calendar, err := run.service.ReturnCalendar(ctx, query, "", "day")
		if err != nil {
			t.Fatal(err)
		}
		output, err := jsoncodec.Marshal([]any{asset, calendar})
		if err != nil {
			t.Fatal(err)
		}
		stats := metrics.snapshot(0)
		counts := analysisReadCounts(stats)
		t.Logf("%s %s by source=%v", from, stats.summary(), counts)
		if before == nil {
			before, baseCounts = output, counts
			continue
		}
		if !bytes.Equal(before, output) {
			t.Fatal("unrelated older history changed outputs")
		}
		for _, table := range []string{"instrument_quotes", "fx_quotes", "activities", "activity_effects"} {
			if baseCounts[table] != counts[table] {
				t.Errorf("%s returned more data after growth: before=%+v after=%+v", table, baseCounts[table], counts[table])
			}
		}
	}
}
