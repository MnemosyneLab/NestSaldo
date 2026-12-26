package sqlite

import (
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestAnalysisQuoteEvidencePreciseFallbacks(t *testing.T) {
	db, repo, household, _, instrument := seedPortfolioRepository(t)
	ctx := t.Context()
	const date = "2026-08-02"
	cutoff := time.Date(2026, 8, 2, 12, 0, 0, 0, time.UTC)
	insertPrice := func(source, kind, effectiveDate, at, created, conversion string, revision int) string {
		t.Helper()
		id := domain.NewInstrumentQuoteID().String()
		_, err := db.SQL.ExecContext(ctx, `INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,
 quoted_at,created_at,observation_kind,effective_date,conversion_json,revision) VALUES(?,?,'123.45678901',?,?,'synthetic',?,?,?,?,?,?)`,
			id, instrument.ID.String(), instrument.QuoteCurrency.String(), source, at, created, kind, effectiveDate, conversion, revision)
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	const before = "2026-08-02T19:59:59.999999999+08:00"
	const after = "2026-08-02T20:00:00.000000001+08:00"
	const created = "2026-08-02T12:00:00Z"
	stamp := insertPrice("manual", "manual", "", "2023-08-02T10:00:00Z", created, "", 1)
	realtime := insertPrice("manual", "manual", "", before, created, "", 1)
	insertPrice("agent", "manual", "", after, created, "", 1)
	insertPrice("provider", "close", "2026-08-01", before, created, "", 5)
	providerClose := insertPrice("provider", "close", date, "2026-08-02T19:20:00+08:00", created, "", 6)
	daily := insertPrice("agent", "close", date, "2026-08-02T11:40:00Z", created, "", 1)
	withdrawn := insertPrice("agent", "close", date, before, created, "", 2)
	earlyMetal := insertPrice("provider", "realtime", "", "2026-08-02T08:00:00Z", created,
		`{"policy":"metal_usd_troy_ounce_v1","rawQuotedAt":"2026-08-01T17:59:00+08:00"}`, 9)
	insertPrice("provider", "realtime", "", "2026-08-02T10:00:00Z", created,
		`{"policy":"metal_usd_troy_ounce_v1","rawQuotedAt":"2026-08-02T10:00:00.000000001Z"}`, 9)
	insertPrice("provider", "realtime", "", "2026-08-02T10:10:00Z", created,
		`{"policy":"metal_usd_troy_ounce_v1","rawQuotedAt":"2026-08-02T10:00:00.000000002Z"}`, 1)
	converted := insertPrice("provider", "realtime", "", "2026-08-02T09:00:00Z", created,
		`{"policy":"metal_usd_troy_ounce_v1","rawQuotedAt":"2026-08-02T18:00:00.000000002+08:00"}`, 2)

	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO agent_quote_batches VALUES('synthetic',?,'hash',?)`, household.ID.String(), created); err != nil {
		t.Fatal(err)
	}
	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO agent_quote_records(id,request_key,household_id,target_type,operation,target_quote_id,source_title,source_url,created_at)
 VALUES(?,'synthetic',?,'instrument','retract',?,'synthetic','',?)`, domain.NewActivityID().String(), household.ID.String(), withdrawn, created); err != nil {
		t.Fatal(err)
	}
	insertRate := func(base, target, source, kind, effectiveDate, at string) string {
		t.Helper()
		id := domain.NewFXQuoteID().String()
		_, err := db.SQL.ExecContext(ctx, `INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,
 quoted_at,created_at,observation_kind,effective_date) VALUES(?,?,?,?,'7.12345678',?,'synthetic',?,?,?,?)`,
			id, household.ID.String(), base, target, source, at, created, kind, effectiveDate)
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	fxStamp := insertRate("EUR", "USD", "manual", "manual", "", "2023-08-02T10:00:00Z")
	earlyFX := insertRate("USD", "CNY", "manual", "manual", "", "2026-08-02T09:00:00Z")
	fxRealtime := insertRate("USD", "CNY", "manual", "manual", "", before)
	fxDaily := insertRate("CNY", "USD", "agent", "daily_reference", date, "2026-08-02T11:40:00Z")
	fxProvider := insertRate("USD", "CNY", "provider", "daily_reference", date, "2026-08-02T19:32:00+08:00")
	insertRate("CNY", "USD", "agent", "daily_reference", date, after)
	withdrawnFX := insertRate("CNY", "USD", "agent", "manual", "", before)
	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO agent_quote_records(id,request_key,household_id,target_type,operation,target_quote_id,source_title,source_url,created_at)
 VALUES(?,'synthetic',?,'fx','retract',?,'synthetic','',?)`, domain.NewActivityID().String(), household.ID.String(), withdrawnFX, created); err != nil {
		t.Fatal(err)
	}
	prices, rates, err := repo.LoadAnalysisQuoteEvidence(ctx, household.ID, domain.AnalysisQuoteRead{
		InstrumentQuoteIDs: []string{stamp, withdrawn},
		FXQuoteIDs:         []string{fxStamp, withdrawnFX, domain.NewFXQuoteID().String()},
		InstrumentFallback: []domain.AnalysisInstrumentQuoteRequest{{InstrumentID: instrument.ID, Cutoff: cutoff}},
		FXFallback:         []domain.AnalysisFXQuoteRequest{{Native: "USD", Base: "CNY", Preference: domain.QuoteSourceManual, Cutoff: cutoff}},
	})
	if err != nil {
		t.Fatal(err)
	}
	assertAnalysisQuoteIDs(t, prices, rates, []string{stamp, realtime, daily, converted}, []string{fxStamp, fxRealtime, fxDaily})

	// On a batch, keep earlier winners as well as the final one. Multiple
	// cutoffs before and at the first observation are ordered by instant.
	var priceRequests []domain.AnalysisInstrumentQuoteRequest
	var fxRequests []domain.AnalysisFXQuoteRequest
	for _, local := range []string{"2022-08-02T20:00:00+08:00", "2026-08-02T16:00:00+08:00", "2026-08-02T19:20:00+08:00",
		"2026-08-02T19:40:00+08:00", "2026-08-02T20:00:00+08:00"} {
		at, err := time.Parse(time.RFC3339Nano, local)
		if err != nil {
			t.Fatal(err)
		}
		priceRequests = append(priceRequests, domain.AnalysisInstrumentQuoteRequest{InstrumentID: instrument.ID, Cutoff: at})
		fxRequests = append(fxRequests, domain.AnalysisFXQuoteRequest{Native: "USD", Base: "CNY", Preference: domain.QuoteSourceManual, Cutoff: at})
	}
	fxRequests = append(fxRequests, domain.AnalysisFXQuoteRequest{Native: "USD", Base: "CNY", Preference: domain.QuoteSourceProvider,
		Cutoff: time.Date(2026, 8, 2, 11, 35, 0, 0, time.UTC)})
	prices, rates, err = repo.LoadAnalysisQuoteEvidence(ctx, household.ID, domain.AnalysisQuoteRead{
		InstrumentFallback: priceRequests, FXFallback: fxRequests,
	})
	if err != nil {
		t.Fatal(err)
	}
	assertAnalysisQuoteIDs(t, prices, rates, []string{stamp, realtime, providerClose, daily, earlyMetal, converted},
		[]string{earlyFX, fxRealtime, fxDaily, fxProvider})
}

func TestAnalysisQuoteEvidenceProviderCorrections(t *testing.T) {
	db, repo, household, _, instrument := seedPortfolioRepository(t)
	ctx := t.Context()
	at := time.Date(2026, 8, 24, 12, 0, 0, 0, time.UTC)
	price := func(provider string, binding, revision int, quoted, created time.Time, conversion string) string {
		t.Helper()
		id := domain.NewInstrumentQuoteID().String()
		_, err := db.SQL.ExecContext(ctx, `INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,
 binding_revision,revision,quoted_at,created_at,observation_kind,conversion_json) VALUES(?,?,'100',?,'provider',?,?,?,?,?,'realtime',?)`,
			id, instrument.ID.String(), instrument.QuoteCurrency.String(), provider, nullablePositiveInt(binding), revision, formatTimestamp(quoted), formatTimestamp(created), conversion)
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	rate := func(provider string, revision int, quoted, created time.Time) string {
		t.Helper()
		id := domain.NewFXQuoteID().String()
		_, err := db.SQL.ExecContext(ctx, `INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,
 revision,quoted_at,created_at,observation_kind) VALUES(?,?,'USD','CNY','7','provider',?,?,?,?,'latest')`,
			id, household.ID.String(), provider, revision, formatTimestamp(quoted), formatTimestamp(created))
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	// A revision outranks a later creation time only within its own
	// provider, binding and observation time. Keep each stream's winner
	// for the cross-provider comparison in currentQuoteSelection.
	early, late := at.Add(-time.Hour), at.Add(time.Hour)
	price("alpha", 1, 7, early, late, "")
	rate("alpha", 7, early, late)
	oldPrice := price("alpha", 1, 8, early, early, "")
	oldRate := rate("alpha", 8, early, early)
	price(" ALPHA ", 0, 1, at, late, "")
	rate(" ALPHA ", 1, at, late)
	correction := price("alpha", 1, 2, at, at, "")
	correctedRate := rate("alpha", 2, at, at)
	newBinding := price("alpha", 2, 1, at, late, "")
	otherPrice := price("beta", 1, 1, at, late, "")
	otherRate := rate("beta", 1, at, late)
	const raw = `{"policy":"metal_usd_troy_ounce_v1","rawQuotedAt":"2026-08-24T11:30:00Z"}`
	price("alpha", 1, 2, at, late, raw)
	converted := price("alpha", 1, 3, at, at, raw)
	otherMetal := price("alpha", 2, 1, at, late, raw)
	for _, tc := range []struct {
		name    string
		cutoffs []time.Time
	}{
		{"single", []time.Time{at}},
		{"batch", []time.Time{at, early, early.Add(-time.Nanosecond)}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var read domain.AnalysisQuoteRead
			for _, cutoff := range tc.cutoffs {
				read.InstrumentFallback = append(read.InstrumentFallback, domain.AnalysisInstrumentQuoteRequest{InstrumentID: instrument.ID, Cutoff: cutoff})
				read.FXFallback = append(read.FXFallback, domain.AnalysisFXQuoteRequest{Native: "USD", Base: "CNY", Preference: domain.QuoteSourceProvider, Cutoff: cutoff})
			}
			prices, rates, err := repo.LoadAnalysisQuoteEvidence(ctx, household.ID, read)
			if err != nil {
				t.Fatal(err)
			}
			wantPrices := []string{correction, newBinding, otherPrice, converted, otherMetal}
			wantRates := []string{correctedRate, otherRate}
			if len(tc.cutoffs) > 1 {
				wantPrices = append(wantPrices, oldPrice)
				wantRates = append(wantRates, oldRate)
			}
			assertAnalysisQuoteIDs(t, prices, rates, wantPrices, wantRates)
		})
	}
}

func assertAnalysisQuoteIDs(t *testing.T, prices []domain.InstrumentQuote, rates []domain.FXQuote, wantPrices, wantRates []string) {
	t.Helper()
	var gotPrices, gotRates []string
	for _, quote := range prices {
		gotPrices = append(gotPrices, quote.ID.String())
	}
	for _, quote := range rates {
		gotRates = append(gotRates, quote.ID.String())
	}
	slices.Sort(gotPrices)
	slices.Sort(gotRates)
	slices.Sort(wantPrices)
	slices.Sort(wantRates)
	if !slices.Equal(gotPrices, wantPrices) || !slices.Equal(gotRates, wantRates) {
		t.Fatalf("prices=%v want=%v rates=%v want=%v", gotPrices, wantPrices, gotRates, wantRates)
	}
}

func TestAnalysisReadQueryPlans(t *testing.T) {
	db, _, household, _, instrument := seedPortfolioRepository(t)
	const cutoff = "2026-08-02T12:00:00.000000000Z"
	const later = "2026-08-03T12:00:00.000000000Z"
	for _, probe := range []struct {
		name, sql string
		args      []any
		search    string
	}{
		{"instrument as-of", analysisInstrumentFallbackSQL("(?,?),(?,?)"), []any{instrument.ID.String(), cutoff, instrument.ID.String(), later, household.ID.String()}, "idx_instrument_quotes_latest"},
		{"FX as-of", analysisFXFallbackSQL("(?,?,?,?),(?,?,?,?)"), []any{"USD", "CNY", "manual", cutoff, "USD", "CNY", "manual", later, household.ID.String()}, "idx_fx_quotes_latest (household_id=? AND base_currency=? AND quote_currency=?)"},
		{"in-window activity", analysisActivityWindowSQL, []any{household.ID.String(), "2026-08-01", "2026-08-05", cutoff, cutoff}, "idx_activities_timeline"},
		{"price stamp", `SELECT q.id FROM instrument_quotes q JOIN instruments i ON i.id=q.instrument_id WHERE i.household_id=? AND q.id IN (?) AND ` + analysisInstrumentVisible,
			[]any{household.ID.String(), domain.NewInstrumentQuoteID().String()}, "sqlite_autoindex_instrument_quotes_1"},
	} {
		t.Run(probe.name, func(t *testing.T) {
			plan := explainAnalysisRead(t, db.SQL, probe.sql, probe.args...)
			t.Log(strings.Join(plan, "\n"))
			if probe.name == "FX as-of" && slices.ContainsFunc(plan, func(row string) bool {
				return strings.Contains(row, "idx_fx_quotes_latest (household_id=?)")
			}) {
				t.Error("one side of the FX pair searches unrelated currencies")
			}
			if probe.name == "in-window activity" && slices.ContainsFunc(plan, func(row string) bool {
				return strings.Contains(row, "idx_activities_local_date (household_id=?)")
			}) {
				t.Error("correction join searches the entire household")
			}
			if strings.Contains(probe.name, "as-of") && slices.ContainsFunc(plan, func(row string) bool {
				return row == "SCAN q" || strings.HasPrefix(row, "SCAN q USING")
			}) {
				t.Error("quote payload join scans the quote table")
			}
			if !slices.ContainsFunc(plan, func(row string) bool {
				return strings.Contains(row, "SEARCH") && strings.Contains(row, probe.search)
			}) {
				t.Errorf("plan does not use %s to search", probe.search)
			}
		})
	}
	var scanStatus bool
	if err := db.SQL.QueryRowContext(t.Context(), `SELECT sqlite_compileoption_used('ENABLE_STMT_SCANSTATUS')`).Scan(&scanStatus); err != nil {
		t.Fatal(err)
	}
	t.Logf("SQLite ENABLE_STMT_SCANSTATUS=%t", scanStatus)
}

func explainAnalysisRead(t *testing.T, q queryer, statement string, args ...any) []string {
	t.Helper()
	rows, err := q.QueryContext(t.Context(), "EXPLAIN QUERY PLAN "+statement, args...)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var result []string
	for rows.Next() {
		var id, parent, unused int
		var detail string
		if err := rows.Scan(&id, &parent, &unused, &detail); err != nil {
			t.Fatal(err)
		}
		result = append(result, detail)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return result
}
