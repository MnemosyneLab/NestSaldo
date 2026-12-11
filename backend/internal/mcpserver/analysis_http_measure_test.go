package mcpserver

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"database/sql/driver"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Opt-in SDK/HTTP measurement. A generated seed can be shared by both
// revisions so fingerprints compare real source IDs as well as values.
// NESTSALDO_ANALYSIS_HTTP=1 go test ./internal/mcpserver -run TestMeasureAnalysisHTTP -v -count=1
func TestMeasureAnalysisHTTP(t *testing.T) {
	if os.Getenv("NESTSALDO_ANALYSIS_HTTP") != "1" {
		t.Skip("set NESTSALDO_ANALYSIS_HTTP=1")
	}
	seed := os.Getenv("NESTSALDO_ANALYSIS_SYNTHETIC_SEED")
	if seed == "" {
		seed = filepath.Join(t.TempDir(), "synthetic-seed.db")
	}
	if _, err := os.Stat(seed); os.IsNotExist(err) {
		staged := filepath.Join(t.TempDir(), "staged-synthetic-seed.db")
		seedAnalysisHTTP(t, staged)
		raw, err := os.ReadFile(staged)
		checkAnalysisHTTP(t, err)
		checkAnalysisHTTP(t, os.WriteFile(seed, raw, 0600))
	} else if err != nil {
		t.Fatal(err)
	}
	end := time.Date(2025, 12, 31, 0, 0, 0, 0, time.UTC)
	for _, days := range []int{30, 60, 180} {
		t.Run(fmt.Sprint(days), func(t *testing.T) {
			// Never mutate the shared seed file. The test fixture supplies real
			// source IDs, revisions, and already-materialized daily snapshots.
			path := filepath.Join(t.TempDir(), "synthetic-run.db")
			raw, err := os.ReadFile(seed)
			if err != nil {
				t.Fatal(err)
			}
			checkAnalysisHTTP(t, os.WriteFile(path, raw, 0600))
			db, err := sqlite.OpenExisting(path)
			checkAnalysisHTTP(t, err)
			t.Cleanup(func() { _ = db.Close() })
			counter := enableAnalysisHTTPCounts(t, db)
			repo := sqlite.NewRepository(db)
			app := application.NewService(repo)
			app.SetClock(func() time.Time { return end.Add(36 * time.Hour) })
			var title, account string
			checkAnalysisHTTP(t, db.SQL.QueryRow(`SELECT name FROM households WHERE singleton_key=1`).Scan(&title))
			if title != "Synthetic analysis HTTP" {
				t.Fatal("expected only the generated synthetic fixture")
			}
			checkAnalysisHTTP(t, db.SQL.QueryRow(`SELECT id FROM accounts WHERE name='Synthetic broker 00'`).Scan(&account))
			s := New(app, t.TempDir(), nil)
			t.Cleanup(s.Close)
			client, wire := connectPayloadProfile(t, s, false)
			left := end.AddDate(0, 0, -days).Format(time.DateOnly)
			from := end.AddDate(0, 0, 1-days).Format(time.DateOnly)
			right := end.Format(time.DateOnly)
			if os.Getenv("NESTSALDO_ANALYSIS_HTTP_WORKFLOW") == "1" {
				measurePeriodContributionWorkflow(t, client, wire, counter, PeriodAnalysisQuery{From: from, To: right, IncludeCash: true})
				return
			}
			for _, probe := range []struct {
				name, tool string
				args       map[string]any
			}{
				{"period", "analyze_period", map[string]any{"query": map[string]any{"from": from, "to": right, "includeCash": true}}},
				{"attribution", "compare_financial_attribution", map[string]any{"leftAsOf": left, "rightAsOf": right}},
				{"account", "compare_financial_attribution", map[string]any{"leftAsOf": left, "rightAsOf": right, "scope": map[string]any{"kind": "accounts", "accountIds": []string{account}}}},
				{"comparison", "compare_financial_context", map[string]any{"leftAsOf": left, "rightAsOf": right}},
				{"context", "get_financial_context", map[string]any{"asOf": right}},
				{"overview", "get_historical_overview", map[string]any{"date": right}},
			} {
				var first map[string]any
				for _, phase := range []string{"cold", "warm1", "warm2", "warm3"} {
					queries, rows, bytes := counter.queries.Load(), counter.rows.Load(), wire.total().Bytes
					preflight, preflightNS := counter.preflights.Load(), counter.preflightNanos.Load()
					start := time.Now()
					first = scaleCapture(t, client, probe.tool, probe.args)
					elapsed := time.Since(start)
					t.Logf("metric days=%d read=%s phase=%s ms=%.3f queries=%d rows=%d wire=%d preflight=%d preflightMs=%.3f", days, probe.name, phase, float64(elapsed)/float64(time.Millisecond), counter.queries.Load()-queries, counter.rows.Load()-rows, wire.total().Bytes-bytes, counter.preflights.Load()-preflight, float64(counter.preflightNanos.Load()-preflightNS)/float64(time.Millisecond))
				}
				if probe.tool == "compare_financial_attribution" {
					link := first["content"].(map[string]any)["attribution"].(map[string]any)
					want := "compatible"
					if os.Getenv("NESTSALDO_ANALYSIS_MISSING") == "1" {
						want = "unavailable"
					}
					if link["status"] != want {
						t.Fatalf("%s attribution status = %v (%v), want %s", probe.name, link["status"], link["mismatchReasons"], want)
					}
					t.Logf("link read=%s status=%v reasons=%v", probe.name, link["status"], link["mismatchReasons"])
				}
				queries, rows, bytes := counter.queries.Load(), counter.rows.Load(), wire.total().Bytes
				calls := wire.total().Calls
				started := time.Now()
				delivered := analysisHTTPFollow(t, client, first, probe.name, from, right)
				elapsed := time.Since(started)
				digest, err := jsoncodec.Marshal(delivered)
				checkAnalysisHTTP(t, err)
				t.Logf("frozen days=%d read=%s calls=%d ms=%.3f queries=%d rows=%d wire=%d digest=%x", days, probe.name, wire.total().Calls-calls, float64(elapsed)/float64(time.Millisecond), counter.queries.Load()-queries, counter.rows.Load()-rows, wire.total().Bytes-bytes, sha256.Sum256(digest))
				if output := os.Getenv("NESTSALDO_ANALYSIS_HTTP_RESULTS"); output != "" {
					checkAnalysisHTTP(t, os.WriteFile(filepath.Join(output, fmt.Sprintf("%d-%s.json", days, probe.name)), digest, 0600))
				}

				if counter.queries.Load() != queries {
					t.Fatal("frozen pages issued SQL")
				}
			}
		})
	}
}

// Profile the common four-tool workflow against the same closed-day seed.
// NESTSALDO_ANALYSIS_HTTP_WORKFLOW=1 selects this probe in TestMeasureAnalysisHTTP.
func measurePeriodContributionWorkflow(t *testing.T, client *mcp.ClientSession, wire *payloadRecorder, counter *analysisHTTPCounts, query PeriodAnalysisQuery) {
	t.Helper()
	for _, phase := range []string{"cold", "warm1", "warm2", "warm3"} {
		results := make([]any, 0, 4)
		queries, rows, bytes := counter.queries.Load(), counter.rows.Load(), wire.total().Bytes
		start := time.Now()
		call := func(tool string, args any) map[string]any {
			beforeQueries, beforeRows, beforeBytes := counter.queries.Load(), counter.rows.Load(), wire.total().Bytes
			started := time.Now()
			value := scaleCapture(t, client, tool, args)
			elapsed := time.Since(started)
			t.Logf("workflow step phase=%s tool=%s ms=%.3f queries=%d rows=%d wire=%d", phase, tool, float64(elapsed)/float64(time.Millisecond), counter.queries.Load()-beforeQueries, counter.rows.Load()-beforeRows, wire.total().Bytes-beforeBytes)
			results = append(results, normalizeAnalysisHTTP(value))
			return value
		}
		period := call("analyze_period", AnalyzePeriodInput{Query: query})
		call("list_contributions", ListContributionsInput{Query: query, ReturnType: "total_return", GroupBy: "instrument", Limit: 5})
		capture := period["captureId"].(string)
		call("get_read_item", ReadItemInput{CaptureID: capture, Section: "returnDays", ID: query.To})
		call("get_read_item", ReadItemInput{CaptureID: capture, Section: "assetDrivers", ID: "fx_impact"})
		elapsed := time.Since(start)
		encoded, err := jsoncodec.Marshal(results)
		checkAnalysisHTTP(t, err)
		t.Logf("workflow phase=%s ms=%.3f queries=%d rows=%d wire=%d digest=%x", phase, float64(elapsed)/float64(time.Millisecond), counter.queries.Load()-queries, counter.rows.Load()-rows, wire.total().Bytes-bytes, sha256.Sum256(encoded))
	}
}

func analysisHTTPFollow(t *testing.T, client *mcp.ClientSession, first map[string]any, kind, from, to string) []any {
	t.Helper()
	out := []any{normalizeAnalysisHTTP(first)}
	readPages := func(capture map[string]any) {
		sections, _ := capture["sections"].(map[string]any)
		for _, name := range slices.Sorted(maps.Keys(sections)) {
			page := sections[name].(map[string]any)["page"].(map[string]any)
			for page["hasMore"] == true {
				next := scaleCapture(t, client, "get_read_page", ReadPageInput{Cursor: page["nextCursor"].(string), Limit: 100})
				if next["captureId"] != capture["captureId"] || next["section"] != name {
					t.Fatal("mixed frozen section")
				}
				out = append(out, normalizeAnalysisHTTP(next))
				page = next["page"].(map[string]any)
			}
		}
	}
	financialPages := func(capture map[string]any) {
		for _, name := range []string{"positions", "gaps", "evidence"} {
			page := capture[name+"Page"].(map[string]any)
			for page["hasMore"] == true {
				next := scaleCapture(t, client, "get_read_page", ReadPageInput{Cursor: page["nextCursor"].(string), Limit: 100})
				if next["section"] != name {
					t.Fatal("mixed frozen financial section")
				}
				out = append(out, normalizeAnalysisHTTP(next))
				page = next["page"].(map[string]any)
			}
		}
	}
	switch kind {
	case "period":
		readPages(first)
		item := func(section, id string) {
			value := scaleCapture(t, client, "get_read_item", ReadItemInput{CaptureID: first["captureId"].(string), Section: section, ID: id, Limit: 3})
			out = append(out, normalizeAnalysisHTTP(value))
			readPages(value)
		}
		for day := from; day <= to; {
			item("returnDays", day)
			at, _ := time.Parse(time.DateOnly, day)
			day = at.AddDate(0, 0, 1).Format(time.DateOnly)
		}
		for _, key := range assetDriverKeys {
			item("assetDrivers", key)
		}
	case "overview":
		readPages(first)
		for _, raw := range payloadSection(t, client, first, "rows") {
			row := raw.(map[string]any)
			item := scaleCapture(t, client, "get_read_item", ReadItemInput{CaptureID: first["captureId"].(string), Section: "rows", ID: row["key"].(string)})
			out = append(out, normalizeAnalysisHTTP(item))
			readPages(item)
		}
	default:
		financialPages(first)
		if kind == "context" {
			positions := first["content"].(map[string]any)["positions"].([]any)
			if len(positions) > 0 {
				item := scaleCapture(t, client, "get_financial_context_item", FinancialContextItemInput{ContextID: first["contextId"].(string), Ref: positions[0].(map[string]any)["ref"].(string)})
				out = append(out, normalizeAnalysisHTTP(item))
				financialPages(item)
			}
		}
	}
	return out
}

func normalizeAnalysisHTTP(value any) any {
	switch v := value.(type) {
	case map[string]any:
		out := make(map[string]any, len(v))
		for key, field := range v {
			switch key {
			case "captureId", "contextId", "comparisonId", "capturedAt", "nextCursor":
				continue
			}
			out[key] = normalizeAnalysisHTTP(field)
		}
		return out
	case []any:
		out := make([]any, 0, len(v))
		for _, field := range v {
			out = append(out, normalizeAnalysisHTTP(field))
		}
		return out
	default:
		return v
	}
}

func seedAnalysisHTTP(t *testing.T, path string) {
	t.Helper()
	ctx := t.Context()
	db, err := sqlite.Open(path)
	checkAnalysisHTTP(t, err)
	defer db.Close()
	repo := sqlite.NewRepository(db)
	app := application.NewService(repo)
	start := time.Date(2024, 6, 1, 12, 0, 0, 0, time.UTC)
	end := time.Date(2025, 12, 31, 0, 0, 0, 0, time.UTC)
	now := start
	app.SetClock(func() time.Time { return now })
	checkAnalysisHTTP(t, app.CompleteOnboarding(ctx, application.OnboardingInput{HouseholdName: "Synthetic analysis HTTP", BaseCurrency: "USD", MemberNames: []string{"Synthetic owner"}, Timezone: "America/New_York", HistoryStartDate: start.Format(time.DateOnly)}))
	members, err := app.ListMembers(ctx, false)
	checkAnalysisHTTP(t, err)
	fx := []string{"EUR", "GBP", "CNY"}
	for _, currency := range fx {
		_, err = app.SetFXPreference(ctx, "USD", currency, "manual")
		checkAnalysisHTTP(t, err)
	}
	var instruments []domain.Instrument
	for i := range 12 {
		currencies := []string{"USD", "EUR", "GBP", "CNY"}
		instrument, err := app.CreateInstrument(ctx, application.InstrumentInput{Name: fmt.Sprintf("Synthetic stock %02d", i), Type: "stock", QuoteCurrency: currencies[i%len(currencies)], QuoteSource: "manual"})
		checkAnalysisHTTP(t, err)
		instruments = append(instruments, instrument)
	}
	var household domain.HouseholdID
	var checking []domain.AccountID
	for i := range 85 {
		input := application.AccountInput{Name: fmt.Sprintf("Synthetic bank %02d", i), AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "100.1234", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{members[0].ID}}
		if i < 6 {
			input.Name, input.AccountType, input.TrackingMode, input.InitialAmount, input.IncludeInPortfolio = fmt.Sprintf("Synthetic broker %02d", i), "brokerage", "holdings", "", true
		}
		a, err := app.CreateAccount(ctx, input)
		checkAnalysisHTTP(t, err)
		household = a.Account.HouseholdID
		if i < 6 {
			for j := range 5 {
				_, err := app.CreateHolding(ctx, application.HoldingInput{AccountID: a.Account.ID.String(), InstrumentID: instruments[(i*3+j)%len(instruments)].ID.String(), Quantity: "2", UnitCost: "95"})
				checkAnalysisHTTP(t, err)
			}
		} else {
			checking = append(checking, a.Account.ID)
		}
	}
	// Bulk synthetic observations on the same active tickers and currency
	// pairs. Include mixed offsets, an older carry and observations after the
	// requested right boundary. Keep IDs identical across revisions.
	tx, err := db.SQL.BeginTx(ctx, nil)
	checkAnalysisHTTP(t, err)
	defer tx.Rollback()
	for day, n := start.AddDate(0, 0, -250), 0; day.Before(end.AddDate(0, 0, 30)); day, n = day.AddDate(0, 0, 1), n+1 {
		if day.Weekday() == time.Saturday || day.Weekday() == time.Sunday {
			continue
		}
		at := day.In(time.FixedZone("synthetic", -7*60*60)).Format(time.RFC3339)
		if n%3 == 0 {
			at = day.Format(time.RFC3339)
		}
		for i, instrument := range instruments {
			_, err := tx.Exec(`INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,quoted_at,created_at,observation_kind,effective_date,value_effective_at) VALUES(?,?,?,?,'manual','manual',?,?,'manual',?,?)`, domain.NewInstrumentQuoteID().String(), instrument.ID.String(), fmt.Sprint(95+i+n%13), instrument.QuoteCurrency.String(), at, at, day.Format(time.DateOnly), at)
			checkAnalysisHTTP(t, err)
		}
		for i, currency := range fx {
			_, err := tx.Exec(`INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at,observation_kind,effective_date,value_effective_at) VALUES(?,?,?,'USD',?,'manual','manual',?,?,'manual',?,?)`, domain.NewFXQuoteID().String(), household.String(), currency, fmt.Sprintf("%d.%04d", 1+i, n%10000), at, at, day.Format(time.DateOnly), at)
			checkAnalysisHTTP(t, err)
		}
	}
	checkAnalysisHTTP(t, tx.Commit())
	if os.Getenv("NESTSALDO_ANALYSIS_MISSING") == "1" {
		_, err := db.SQL.Exec(`DELETE FROM fx_quotes WHERE base_currency='EUR'`)
		checkAnalysisHTTP(t, err)
	}
	now = end.Add(36 * time.Hour)
	for i := range 72 {
		amount, err := domain.ParseMoney(fmt.Sprintf("1.%04d", 1200+i), "USD")
		checkAnalysisHTTP(t, err)
		_, err = app.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: household, AccountID: checking[i%len(checking)], Amount: amount, Reason: domain.ReasonIncome, EffectiveAt: end.AddDate(0, 0, -i*2).Add(16 * time.Hour)})
		checkAnalysisHTTP(t, err)
	}
	for cursor := end.AddDate(0, 0, -180); !cursor.After(end); {
		last := cursor.AddDate(0, 0, 30)
		if last.After(end) {
			last = end
		}
		_, err = app.RebuildHistoricalSnapshots(ctx, cursor.Format(time.DateOnly), last.Format(time.DateOnly))
		checkAnalysisHTTP(t, err)
		cursor = last.AddDate(0, 0, 1)
	}
	_, err = db.SQL.Exec(`PRAGMA wal_checkpoint(TRUNCATE)`)
	checkAnalysisHTTP(t, err)
}

func checkAnalysisHTTP(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func enableAnalysisHTTPCounts(t *testing.T, db *sqlite.DB) *analysisHTTPCounts {
	t.Helper()
	driverBase := db.SQL.Driver()
	checkAnalysisHTTP(t, db.SQL.Close())
	counter := &analysisHTTPCounts{}
	counted := sql.OpenDB(analysisHTTPConnector{driverBase, counter, db.Path + "?_txlock=immediate&_pragma=busy_timeout%3d5000&_pragma=foreign_keys%3d1&_pragma=recursive_triggers%3d1"})
	counted.SetMaxOpenConns(1)
	db.SQL = counted
	return counter
}

type analysisHTTPCounts struct{ queries, rows, preflights, preflightNanos atomic.Int64 }

type analysisHTTPConnector struct {
	base   driver.Driver
	counts *analysisHTTPCounts
	dsn    string
}

func (c analysisHTTPConnector) Driver() driver.Driver { return c.base }
func (c analysisHTTPConnector) Connect(context.Context) (driver.Conn, error) {
	conn, err := c.base.Open(c.dsn)
	if err != nil {
		return nil, err
	}
	return &analysisHTTPConn{Conn: conn, counts: c.counts}, nil
}

type analysisHTTPConn struct {
	driver.Conn
	counts *analysisHTTPCounts
}

func (c *analysisHTTPConn) BeginTx(ctx context.Context, opts driver.TxOptions) (driver.Tx, error) {
	return c.Conn.(driver.ConnBeginTx).BeginTx(ctx, opts)
}
func (c *analysisHTTPConn) ExecContext(ctx context.Context, query string, args []driver.NamedValue) (driver.Result, error) {
	return c.Conn.(driver.ExecerContext).ExecContext(ctx, query, args)
}
func (c *analysisHTTPConn) QueryContext(ctx context.Context, query string, args []driver.NamedValue) (driver.Rows, error) {
	c.counts.queries.Add(1)
	preflight := strings.HasPrefix(query, "SELECT * FROM (") && strings.HasSuffix(query, ") LIMIT 0") || strings.HasPrefix(query, "SELECT COUNT(*), COALESCE(SUM(") || strings.HasPrefix(query, "SELECT COUNT(*),COALESCE(SUM(")
	start := time.Now()
	rows, err := c.Conn.(driver.QueryerContext).QueryContext(ctx, query, args)
	if err != nil {
		return nil, err
	}
	result := &analysisHTTPRows{Rows: rows, count: &c.counts.rows}
	if preflight {
		c.counts.preflights.Add(1)
		result.started, result.preflightNanos = start, &c.counts.preflightNanos
	}
	return result, nil
}

type analysisHTTPRows struct {
	driver.Rows
	count          *atomic.Int64
	started        time.Time
	preflightNanos *atomic.Int64
}

func (r *analysisHTTPRows) Next(values []driver.Value) error {
	err := r.Rows.Next(values)
	if err == nil {
		r.count.Add(1)
	}
	return err
}

func (r *analysisHTTPRows) Close() error {
	err := r.Rows.Close()
	if r.preflightNanos != nil {
		r.preflightNanos.Add(time.Since(r.started).Nanoseconds())
	}
	return err
}
