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
		if strings.Contains(sql, "from winners") && strings.Contains(sql, "join fx_quotes q using (id)") {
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

// Exercise the actual unstamped snapshot path for the same held instrument and
// FX pair on every day, including the opening basis from the previous close.
func TestAnalysisUnstampedFallbackGrowthOnSameKeys(t *testing.T) {
	ctx := t.Context()
	fixture := newReviewPerfFixture(t, reviewPerfConfig{Accounts: 2, Instruments: 2, Holdings: 2, Rules: 1,
		HistoryDays: 45, Quotes: 90})
	instrument := fixture.instruments[1].ID
	household := fixture.householdID
	firstClose := fixture.start.AddDate(0, 0, 14)
	from := firstClose.AddDate(0, 0, 1)
	to := from.AddDate(0, 0, 29)
	priceID, fxID := domain.NewInstrumentQuoteID(), domain.NewFXQuoteID()
	const carry = "2025-10-27T17:00:00+08:00"
	for _, seed := range []struct {
		statement string
		args      []any
	}{
		{`DELETE FROM instrument_quotes WHERE instrument_id=? AND source_kind='agent'`, []any{instrument}},
		{`DELETE FROM fx_quotes WHERE household_id=? AND base_currency='USD' AND quote_currency='CNY'`, []any{household}},
		{`INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,quoted_at,created_at)
 VALUES(?,?,'110','USD','manual','synthetic',?,?)`, []any{priceID, instrument, carry, carry}},
		{`INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at)
 VALUES(?,?,'USD','CNY','7','manual','synthetic',?,?)`, []any{fxID, household, carry, carry}},
	} {
		if _, err := fixture.db.SQL.ExecContext(ctx, seed.statement, seed.args...); err != nil {
			t.Fatal(err)
		}
	}
	if err := fixture.service.ensureClosedDaySnapshots(ctx, fixture.start.Format(time.DateOnly), to.Format(time.DateOnly)); err != nil {
		t.Fatal(err)
	}
	updated, err := fixture.db.SQL.ExecContext(ctx, `UPDATE daily_valuation_snapshot_items SET quote_id=NULL, fx_quote_id=NULL
 WHERE instrument_id=? AND quote_id=? AND fx_quote_id=?
 AND snapshot_id IN (SELECT id FROM daily_valuation_snapshots WHERE local_date BETWEEN ? AND ?)`,
		instrument, priceID, fxID, firstClose.Format(time.DateOnly), to.Format(time.DateOnly))
	if err != nil {
		t.Fatal(err)
	}
	if count, err := updated.RowsAffected(); err != nil || count != 31 {
		t.Fatalf("wanted 31 closes with the carry price and FX stamps, cleared %d: %v", count, err)
	}

	grown := cloneReviewPerfFixture(t, fixture)
	const oldTimes = `WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<3000),
 old(x, at) AS (SELECT x, strftime('%Y-%m-%dT%H:%M:%SZ','2025-10-18T00:00:00Z',printf('+%d seconds',x)) FROM n) `
	if _, err := grown.db.SQL.ExecContext(ctx, oldTimes+`
 INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,quoted_at,created_at)
 SELECT printf('00000000-0000-4000-8014-%012x',x),?,'17','USD','manual','synthetic',at,at FROM old`, instrument); err != nil {
		t.Fatal(err)
	}
	if _, err := grown.db.SQL.ExecContext(ctx, oldTimes+`
 INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at)
 SELECT printf('00000000-0000-4000-8015-%012x',x),?,'USD','CNY','2','manual','synthetic',at,at FROM old`, household); err != nil {
		t.Fatal(err)
	}
	query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeInstrument, ID: instrument.String()},
		Basis: domain.ReturnBasisInvestment, From: domain.LocalDate(from.Format(time.DateOnly)), To: domain.LocalDate(to.Format(time.DateOnly)),
		Valuation: domain.ValuationBase, IncludeCash: true}
	project := func(app *Service) []byte {
		t.Helper()
		asset, err := app.NativeAssetChange(ctx, query)
		if err != nil {
			t.Fatal(err)
		}
		calendar, err := app.ReturnCalendar(ctx, query, "", "day")
		if err != nil {
			t.Fatal(err)
		}
		if asset.Status != domain.CompletenessOK || calendar.Status != domain.CompletenessOK {
			t.Fatalf("carry case must produce complete valuations: asset=%s return=%s", asset.Status, calendar.Status)
		}
		out, err := jsoncodec.Marshal([]any{asset, calendar})
		if err != nil {
			t.Fatal(err)
		}
		return out
	}
	var before []byte
	var beforeTotal analysisReadCount
	for _, run := range []struct {
		name string
		reviewFullPipelineFixture
	}{{"before", fixture}, {"after", grown}} {
		t.Run(run.name, func(t *testing.T) {
			metrics := enableReviewSQLMetrics(t, run.reviewFullPipelineFixture)
			run.service.invalidateAnalysis()
			output := project(run.service)
			stats := metrics.snapshot(0)
			for _, table := range []string{"instrument_quotes", "fx_quotes"} {
				var count analysisReadCount
				var elapsed time.Duration
				for _, statement := range stats.statements {
					if strings.HasPrefix(statement.query, "WITH requests(") && strings.Contains(statement.query, " JOIN "+table+" q USING (id)") {
						count.Queries += statement.queries
						count.Rows += statement.rows
						elapsed += statement.queryTime
					}
				}
				// One read per projection, and only the winning carry observation
				// materialized across the 31 cutoffs in each read.
				if count != (analysisReadCount{Queries: 2, Rows: 2}) {
					t.Errorf("%s fallback: got %+v, want 2 queries returning one row each", table, count)
				}
				t.Logf("%s fallback: queries=%d rows=%d query-to-close=%s", table, count.Queries, count.Rows, elapsed)
			}
			total := analysisReadCount{Queries: stats.queries, Rows: stats.rows}
			t.Logf("total: queries=%d rows=%d", total.Queries, total.Rows)
			if before == nil {
				before, beforeTotal = output, total
			} else if !bytes.Equal(before, output) || beforeTotal != total {
				t.Errorf("same-key history changed projection bytes or driver counts: before=%+v after=%+v", beforeTotal, total)
			}

			// The complete-history readers feed the same Go resolver independently
			// of SQL candidate selection. Compare every output field and coverage.
			full := NewService(&fullAnalysisFallbackRepository{Repository: run.service.repository})
			full.setClock(run.service.clock)
			if !bytes.Equal(output, project(full)) {
				t.Fatal("bounded fallback and full-history projections differ")
			}
		})
	}
}

func TestAnalysisFallbackUsesFirstDayCorrectedEventInstant(t *testing.T) {
	ctx := t.Context()
	app, db, owner, now := overviewFixture(t)
	account := overviewAccount(t, app, owner, "Synthetic USD", "brokerage", "asset", "holdings", "USD", "")
	if _, err := app.fixtureAppendAccountCashValue(ctx, account.Account.ID, "100", "USD", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := app.AppendManualFXQuote(ctx, "USD", "CNY", "6", "2026-08-01T12:00:00Z"); err != nil {
		t.Fatal(err)
	}
	if _, err := app.fixtureSetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := app.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	const midnight = "2026-08-02T00:00:00+08:00"
	at, err := time.Parse(time.RFC3339Nano, midnight)
	if err != nil {
		t.Fatal(err)
	}
	*now = at.Add(time.Hour)
	deposit := domain.MoneyAddedInput{HouseholdID: account.Account.HouseholdID, AccountID: account.Account.ID,
		Amount: mustMoney(t, "10", "USD"), Reason: domain.ReasonContribution, EffectiveAt: at}
	original, err := app.RecordChange(ctx, deposit)
	if err != nil {
		t.Fatal(err)
	}
	*now = at.AddDate(0, 0, 2)
	deposit.Amount = mustMoney(t, "20", "USD")
	corrected, err := app.FixChange(ctx, original.Activity.ID, deposit)
	if err != nil {
		t.Fatal(err)
	}
	// Imported correction metadata has a stale civil label and the
	// replacement's audit date. Only the root's economic instant is relevant.
	if _, err := db.SQL.ExecContext(ctx, `UPDATE activities SET effective_at=?,effective_local_date='2026-08-31' WHERE id=?`,
		midnight, original.Activity.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.SQL.ExecContext(ctx, `UPDATE activities SET effective_at=?,effective_local_date='2026-08-04' WHERE id=?`,
		now.Format(time.RFC3339Nano), corrected.Activity.ID); err != nil {
		t.Fatal(err)
	}

	for _, quote := range []struct{ rate, at string }{
		{"7", "2026-08-01T23:59:59.999999999+08:00"}, // Last quote known at the event.
		{"9", "2026-08-01T16:00:00.000000001Z"},      // First quote after the event.
	} {
		if _, err := db.SQL.ExecContext(ctx, `INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,
 quoted_at,created_at,observation_kind) VALUES(?,?,'USD','CNY',?,'manual','synthetic',?,?,'manual')`,
			domain.NewFXQuoteID(), account.Account.HouseholdID, quote.rate, quote.at, quote.at); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := app.RebuildHistoricalSnapshots(ctx, "2026-08-01", "2026-08-02"); err != nil {
		t.Fatal(err)
	}
	query := analysisBaseQuery(domain.ValuationBase)
	read := func(service *Service) []byte {
		t.Helper()
		asset, err := service.NativeAssetChange(ctx, query)
		if err != nil {
			t.Fatal(err)
		}
		var flow *domain.SignedMoney
		for _, row := range asset.Waterfall {
			if row.Bucket == domain.BucketExternalFlow {
				flow = row.Amount
			}
		}
		if flow == nil || flow.CanonicalAmount() != "140" || flow.Currency() != "CNY" {
			t.Fatalf("the corrected opening-day deposit must use USD 20 × 7, got %+v", flow)
		}
		calendar, err := service.ReturnCalendar(ctx, query, "", "day")
		if err != nil {
			t.Fatal(err)
		}
		encoded, err := jsoncodec.Marshal([]any{asset, calendar})
		if err != nil {
			t.Fatal(err)
		}
		return encoded
	}
	full := NewService(&fullAnalysisFallbackRepository{Repository: app.repository})
	full.setClock(app.clock)
	if !bytes.Equal(read(app), read(full)) {
		t.Fatal("single-day corrected event projections differ from complete-history readers")
	}
}
