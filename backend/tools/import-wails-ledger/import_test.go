//go:build wailsledgerimport

package main

import (
	"bytes"
	"database/sql"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func fixtureClock() time.Time { return time.Date(2026, 1, 4, 3, 0, 0, 0, time.UTC) }

func TestImportWailsFixtureAndRestoreNativeBackup(t *testing.T) {
	source := fixtureCopy(t)
	before := readFile(t, source)
	output := filepath.Join(t.TempDir(), "new-native")
	report, err := run(t.Context(), source, output, false, fixtureClock)
	if err != nil {
		t.Fatal(err)
	}
	assertOriginal(t, source, before)
	if report.BaseCurrency != "USD" || report.Timezone != "Asia/Singapore" ||
		report.FirstDay != "2026-01-02" || report.LastClosedDay != "2026-01-03" ||
		report.SnapshotDays != 2 || report.IncompleteDays != 0 ||
		report.ExcludedRows["daily_valuation_snapshots"] != 2 ||
		report.ExcludedRows["liquidity_reservations"] != 1 ||
		report.CopiedRows["activity_mutation_keys"] != 1 ||
		report.ExcludedRows["app_configuration.agent_and_assistant"] != 3 ||
		report.TransformedRows["investment_review_rule_priorities"] != 1 ||
		report.ReviewPairs != 3 || report.ReviewDays != 6 {
		t.Fatalf("unexpected report: %+v", report)
	}
	outputFiles, err := os.ReadDir(output)
	if err != nil || len(outputFiles) != 2 {
		t.Fatalf("unexpected output directory: %v, %v", outputFiles, err)
	}
	var published Report
	if err := jsoncodec.Unmarshal(readFile(t, filepath.Join(output, ReportName)), &published); err != nil ||
		!reflect.DeepEqual(published, report) {
		t.Fatalf("unexpected published report: %+v, %v", published, err)
	}

	db, pkg := restoreFixture(t, output)
	assertScalar(t, db.SQL, `SELECT COUNT(*) FROM sqlite_schema
		WHERE instr(lower(COALESCE(sql, '')), 'liquidity_reservations') > 0
		   OR instr(lower(COALESCE(sql, '')), 'product_operation_reservations') > 0`, "0")
	assertScalar(t, db.SQL, "PRAGMA integrity_check", "ok")
	assertScalar(t, db.SQL, "SELECT COUNT(*) FROM pragma_foreign_key_check", "0")
	if bytes.Contains(pkg.Database, []byte("Synthetic retired reservation")) {
		t.Fatal("excluded reservation reached archive")
	}
	app := application.NewService(sqlite.NewRepository(db))
	app.SetClock(fixtureClock)
	boot, err := app.Bootstrap(t.Context())
	if err != nil || boot.Household == nil || boot.Household.BaseCurrency != "USD" ||
		len(boot.Members) != 2 || len(boot.Groups) != 1 || len(boot.Institutions) != 1 {
		t.Fatalf("native bootstrap: %+v, %v", boot, err)
	}
	accounts, err := app.ListAccounts(t.Context(), domain.AccountFilter{})
	if err != nil || len(accounts) != 3 {
		t.Fatalf("native accounts: %+v, %v", accounts, err)
	}
	for _, record := range accounts {
		if record.Account.Name == "Exact cash" {
			if record.LatestValue == nil || record.LatestValue.Amount.CanonicalAmount() != "876543210987.1238" ||
				record.Account.InstitutionID == nil || record.Account.GroupID == nil || record.Ownership.Shares()[0].ShareBPS != 6250 ||
				record.Ownership.Shares()[1].ShareBPS != 3750 {
				t.Fatalf("native exact cash account: %+v", record)
			}
		}
	}
	overview, err := app.Overview(t.Context(), domain.AccountFilter{})
	if err != nil || !overview.Complete || overview.NetWorth.String() != "876543211223.8134875" ||
		overview.ValuationTimezone != "Asia/Singapore" {
		t.Fatalf("native current valuation: %s, timezone %s, complete %t, error %v",
			overview.NetWorth.String(), overview.ValuationTimezone, overview.Complete, err)
	}
	// Both manual observations were recorded at Singapore midnight, still
	// January 1 in UTC. Overview exposes separate price and FX references.
	const referenceDay = "2026-01-02"
	reference := domain.ReferenceDates{Oldest: referenceDay, Newest: referenceDay}
	quality := overview.DisplayValuation.NetWorth.Quality
	if quality.PriceReferenceDates != reference || quality.FXReferenceDates != reference {
		t.Fatalf("current reference dates: price %+v, FX %+v, want %+v for both",
			quality.PriceReferenceDates, quality.FXReferenceDates, reference)
	}
	sourceDB := openSQL(t, source)
	for _, ledgerSQL := range []*sql.DB{sourceDB, db.SQL} {
		assertScalar(t, ledgerSQL, `SELECT substr(quoted_at,1,19) || '/' || COALESCE(effective_date,'') FROM instrument_quotes`, "2026-01-01T16:00:00/")
		assertScalar(t, ledgerSQL, `SELECT substr(quoted_at,1,19) || '/' || COALESCE(effective_date,'') FROM fx_quotes`, "2026-01-01T16:00:00/")
	}
	holding := scalar[string](t, sourceDB, "SELECT id FROM holdings")
	gain, err := app.HoldingGain(t.Context(), domain.HoldingID(holding))
	if err != nil || gain.Quantity != "3.75" || gain.TotalCost == nil ||
		gain.TotalCost.Amount != "40.864" || gain.TotalCost.Currency != "EUR" {
		t.Fatalf("native cost replay: %+v, %v", gain, err)
	}
	assertScalar(t, db.SQL, "SELECT amount FROM account_cash_values ORDER BY effective_at DESC,created_at DESC,id DESC LIMIT 1", "90")
	assertScalar(t, db.SQL, "SELECT unit_cost FROM history_origin_components WHERE component_kind='holding_quantity'", "12.3456")
	assertScalar(t, db.SQL, `SELECT v.amount FROM activity_correction_groups g JOIN activity_effects e ON e.activity_id=g.replacement_activity_id
		JOIN account_values v ON v.activity_effect_id=e.id WHERE v.projection_kind='event'`, "50.01")
	assertScalar(t, db.SQL, "SELECT id FROM activity_correction_groups", scalar[string](t, sourceDB, "SELECT id FROM activity_correction_groups"))
	assertScalar(t, db.SQL, "SELECT effective_local_date FROM activities WHERE kind='buy'", "2026-01-03")
	assertScalar(t, db.SQL, "SELECT substr(effective_at,1,10) FROM activities WHERE kind='buy'", "2026-01-02")
	assertScalar(t, db.SQL, "SELECT COUNT(*) FROM activities", 7)
	assertScalar(t, db.SQL, "SELECT COUNT(*) FROM activities r JOIN activities a ON a.id=r.reverses_activity_id WHERE r.kind='reversal' AND a.kind='cash_out'", 1)
	assertScalar(t, db.SQL, "SELECT activity_id FROM activity_mutation_keys", scalar[string](t, sourceDB, "SELECT activity_id FROM activity_mutation_keys"))

	for date, expected := range map[string]string{"2026-01-02": "876543211186.5769", "2026-01-03": "876543211223.8135"} {
		query := "SELECT net_worth_amount FROM daily_valuation_snapshots WHERE local_date=?"
		assertScalar(t, db.SQL, query, expected, date)
		assertScalar(t, sourceDB, query, expected, date)
	}
	assertScalar(t, db.SQL, `SELECT COUNT(*) FROM daily_valuation_snapshot_items s JOIN instrument_quotes q ON q.id=s.quote_id
		JOIN fx_quotes f ON f.id=s.fx_quote_id WHERE q.unit_price='20.25' AND f.rate='1.125'`, 2)
	trend, err := app.NetWorthTrend(t.Context(), domain.TrendRange("2026-01-02:2026-01-03"))
	if err != nil || len(trend.Points) != 2 {
		t.Fatalf("native closed trend: got %d points, error %v", len(trend.Points), err)
	}
	for index, expected := range []struct{ day, netWorth string }{
		{"2026-01-02", "876543211186.5769"}, {"2026-01-03", "876543211223.8135"},
	} {
		point := trend.Points[index]
		quality := point.DisplayValuation.NetWorth.Quality
		if point.LocalDate != expected.day || point.Current || !point.Complete ||
			point.NetWorth == nil || point.NetWorth.CanonicalAmount() != expected.netWorth ||
			quality.OldestMarketDate == nil || *quality.OldestMarketDate != referenceDay ||
			quality.NewestMarketDate == nil || *quality.NewestMarketDate != referenceDay {
			t.Fatalf("native closed trend %s: got %+v with quality %+v, want %s and reference day %s",
				expected.day, point, quality, expected.netWorth, referenceDay)
		}
	}
	assertScalar(t, db.SQL, "PRAGMA application_id", 0x4e575549)
	assertScalar(t, db.SQL, "PRAGMA user_version", nativeSchema)
	assertScalar(t, db.SQL, "SELECT group_concat(severity,',') FROM (SELECT severity FROM investment_review_rules ORDER BY severity)", "p0,p1,p2")
	archiveDBPath := filepath.Join(t.TempDir(), "archived.sqlite")
	if err := backup.ExtractDatabase(pkg, archiveDBPath); err != nil {
		t.Fatal(err)
	}
	archiveDB := openSQL(t, archiveDBPath)
	assertScalar(t, archiveDB, "SELECT projection_status FROM investment_review_control", "complete")
	// Native restore deliberately starts a new tracking epoch and marks the
	// publication pending. The installed ledger must refresh successfully too.
	assertScalar(t, db.SQL, "SELECT projection_status FROM investment_review_control", "pending")
	if _, err := app.ReconcileInvestmentReviewsV2(t.Context()); err != nil {
		t.Fatal(err)
	}
	// Verify durable settings emitted by the importer are canonical so toggling
	// non-financial preferences folds cleanly without marking reports stale.
	rawSettings, found, err := sqlite.NewConfigurationRepository(db).LoadConfiguration(settings.DurableSettingsKey)
	if err != nil || !found {
		t.Fatalf("durable settings missing: found=%t err=%v", found, err)
	}
	var updated map[string]any
	if err := jsoncodec.Unmarshal(rawSettings, &updated); err != nil {
		t.Fatal(err)
	}
	updated["auto_generate_reports"] = true
	nextSettings, err := jsoncodec.Marshal(struct {
		Currency            string `json:"currency"`
		Timezone            string `json:"timezone"`
		FXProvider          string `json:"fx_provider"`
		QuoteCacheTTL       string `json:"quote_cache_ttl"`
		CoinGeckoAPIKey     string `json:"coingecko_api_key"`
		AutoGenerateReports bool   `json:"auto_generate_reports,omitempty"`
	}{
		Currency:            updated["currency"].(string),
		Timezone:            updated["timezone"].(string),
		FXProvider:          updated["fx_provider"].(string),
		QuoteCacheTTL:       updated["quote_cache_ttl"].(string),
		CoinGeckoAPIKey:     updated["coingecko_api_key"].(string),
		AutoGenerateReports: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if !settings.OnlyNonFinancialSettingsChanged(rawSettings, nextSettings) {
		t.Fatalf("imported durable settings %s failed non-financial fold check", string(rawSettings))
	}
	rules, err := app.ListReviewRulesV2(t.Context(), "", 10)
	byName := make(map[string]domain.ReviewRule)
	for _, rule := range rules {
		byName[rule.Name] = rule
	}
	if err != nil || len(rules) != 3 || byName["Synthetic p0"].Severity != "p0" ||
		byName["Synthetic warning"].Severity != "p1" || byName["Synthetic notice"].Severity != "p2" {
		t.Fatalf("native review rules: %+v, %v", rules, err)
	}
	for _, name := range []string{"Synthetic p0", "Synthetic warning", "Synthetic notice"} {
		ruleID := string(byName[name].ID)
		assertScalar(t, archiveDB, "SELECT predicate_truth FROM investment_review_daily_results WHERE rule_id=? AND on_date='2026-01-03'", "true", ruleID)
		assertScalar(t, db.SQL, "SELECT predicate_truth FROM investment_review_daily_results WHERE rule_id=? AND on_date='2026-01-03'", "true", ruleID)
		assertScalar(t, db.SQL, "SELECT policy_state FROM investment_review_evaluation_state WHERE rule_id=?", "triggered", ruleID)
		assertScalar(t, db.SQL, "SELECT id FROM investment_review_episodes WHERE rule_id=?", scalar[string](t, sourceDB, "SELECT id FROM investment_review_episodes WHERE rule_id=?", ruleID), ruleID)
	}
	p0 := string(byName["Synthetic p0"].ID)
	assertScalar(t, db.SQL, "SELECT acknowledged_at FROM investment_review_episodes WHERE rule_id=?",
		scalar[string](t, sourceDB, "SELECT acknowledged_at FROM investment_review_episodes WHERE rule_id=?", p0), p0)
	assertScalar(t, db.SQL, "SELECT COUNT(*) FROM app_configuration", 1)
	assertScalar(t, db.SQL, "SELECT json_extract(value,'$.quote_cache_ttl') FROM app_configuration WHERE key='settings'", "24h")
	assertScalar(t, db.SQL, "SELECT json_extract(value,'$.timezone') FROM app_configuration WHERE key='settings'", "Asia/Singapore")
	if bytes.Contains(pkg.Database, []byte("synthetic-secret")) || bytes.Contains(pkg.Settings, []byte("synthetic-secret")) {
		t.Fatal("excluded credential material reached the archive")
	}
}

func TestImportReadsUncheckpointedWAL(t *testing.T) {
	source := fixtureCopy(t)
	writer := openSQL(t, source)
	assertScalar(t, writer, "PRAGMA journal_mode=WAL", "wal")
	execSQL(t, writer, "PRAGMA wal_autocheckpoint=0")
	execSQL(t, writer, "UPDATE members SET note='committed only in WAL' WHERE name='First owner'")
	before, walBefore, shmBefore := readFile(t, source), readFile(t, source+"-wal"), readFile(t, source+"-shm")
	if bytes.Contains(before, []byte("committed only in WAL")) || !bytes.Contains(walBefore, []byte("committed only in WAL")) {
		t.Fatal("fixture edit was not confined to the WAL")
	}
	output := filepath.Join(t.TempDir(), "new-native")
	if _, err := run(t.Context(), source, output, false, fixtureClock); err != nil {
		t.Fatal(err)
	}
	assertSameBytes(t, source, before)
	assertSameBytes(t, source+"-wal", walBefore)
	assertSameBytes(t, source+"-shm", shmBefore)
	db, _ := restoreFixture(t, output)
	assertScalar(t, db.SQL, "SELECT note FROM members WHERE name='First owner'", "committed only in WAL")
}

func TestImportCheckOnly(t *testing.T) {
	source := fixtureCopy(t)
	before := readFile(t, source)
	tmp := t.TempDir()
	t.Setenv("TMPDIR", tmp)
	report, err := run(t.Context(), source, "", true, fixtureClock)
	if err != nil || !report.CheckOnly || report.Archive != "" || report.SnapshotDays != 2 {
		t.Fatalf("check: %+v, %v", report, err)
	}
	assertOriginal(t, source, before)
	assertNoEntries(t, tmp)
}

func TestImportRejectsIncompatibleSourceAndCleansStaging(t *testing.T) {
	for _, test := range []struct{ name, change, want string }{
		{"older version", "PRAGMA user_version=22", "user_version=22"},
		{"future version", "PRAGMA user_version=24", "user_version=24"},
		{"foreign application", "PRAGMA application_id=1314346313", "unsupported Wails database identity"},
		{"unknown layout", "CREATE TABLE unclassified_fact(id TEXT)", "unclassified source table"},
		{"unknown column", "ALTER TABLE account_values ADD COLUMN extra TEXT", "unrecognized columns in account_values"},
		{"legacy rule", "UPDATE investment_review_rules SET evaluator='legacy_v1'", "legacy investment review rules"},
		{"invalid rule spec", "UPDATE investment_review_rule_versions SET canonical_spec_json='{}'", "incompatible specification"},
		{"invalid rule hash", "UPDATE investment_review_rule_versions SET semantic_hash='wrong'", "invalid semantic hash"},
		{"mobile audit", "INSERT INTO app_configuration VALUES('mobile.record-audit.v1.synthetic','{}')", "mobile receipts or audit records"},
		{"unknown config", "INSERT INTO app_configuration VALUES('future.synthetic','{}')", "unclassified application configuration"},
		{"wrong local day", "UPDATE activities SET effective_local_date='2026-01-01'", "local date disagree"},
		{"duplicate projection", `INSERT INTO account_values SELECT 'duplicate',account_id,value_kind,amount,currency,effective_at,created_at,
			activity_effect_id,projection_kind FROM account_values WHERE projection_kind='event' LIMIT 1`, "duplicate activity event projection"},
		{"invalid amount after copying", "UPDATE account_values SET amount='not-decimal'", "verify imported native facts"},
	} {
		t.Run(test.name, func(t *testing.T) {
			source := fixtureCopy(t)
			db := openSQL(t, source)
			execSQL(t, db, test.change)
			if err := db.Close(); err != nil {
				t.Fatal(err)
			}
			before := readFile(t, source)
			dir := t.TempDir()
			_, err := run(t.Context(), source, filepath.Join(dir, "new-native"), false, fixtureClock)
			if err == nil || !strings.Contains(err.Error(), test.want) {
				t.Fatalf("failure = %v, want %q", err, test.want)
			}
			assertOriginal(t, source, before)
			assertNoEntries(t, dir)
		})
	}
}

func TestImportRefusesExistingOutputAndAtomicPublishRace(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "source")
	if err := os.WriteFile(source, []byte("unused"), 0o600); err != nil {
		t.Fatal(err)
	}
	output := filepath.Join(root, "existing")
	if err := os.Mkdir(output, 0o700); err != nil {
		t.Fatal(err)
	}
	_, err := run(t.Context(), source, output, false, fixtureClock)
	if !errors.Is(err, os.ErrExist) {
		t.Fatalf("existing output: %v", err)
	}
	staged := filepath.Join(root, "staged")
	if err := os.Mkdir(staged, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := publishDirectory(staged, output); !errors.Is(err, os.ErrExist) {
		t.Fatalf("late output collision: %v", err)
	}
	assertNoEntries(t, output)
	assertNoEntries(t, staged)
}

func fixtureCopy(t *testing.T) string {
	t.Helper()
	fixture := os.Getenv("NESTSALDO_WAILS_IMPORT_FIXTURE")
	if fixture == "" {
		t.Skip("generate the pinned Wails fixture with ./test-import-wails-ledger")
	}
	path := filepath.Join(t.TempDir(), "fixture # & ?.sqlite")
	if err := os.WriteFile(path, readFile(t, fixture), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func restoreFixture(t *testing.T, output string) (*sqlite.DB, backup.Package) {
	t.Helper()
	pkg, err := backup.ReadPackage(filepath.Join(output, ArchiveName))
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "ledger.sqlite")
	if err := backup.InstallRestore(t.Context(), path, pkg, nil, backup.RestoreClasses{}, fixtureClock()); err != nil {
		t.Fatal(err)
	}
	store := settings.NewStore(filepath.Join(dir, "settings.json"))
	if err := backup.ReconcileOnStartup(path, store); err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.OpenExisting(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	if err := store.Attach(sqlite.NewConfigurationRepository(db)); err != nil {
		t.Fatal(err)
	}
	return db, pkg
}

func openSQL(t *testing.T, path string) *sql.DB {
	t.Helper()
	uri := url.URL{Scheme: "file", Path: filepath.ToSlash(path), RawQuery: "mode=rw"}
	db, err := sql.Open("sqlite", uri.String())
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { db.Close() })
	return db
}

func execSQL(t *testing.T, db *sql.DB, query string) {
	t.Helper()
	if _, err := db.Exec(query); err != nil {
		t.Fatal(err)
	}
}

func readFile(t *testing.T, path string) []byte {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func assertOriginal(t *testing.T, path string, before []byte) {
	t.Helper()
	assertSameBytes(t, path, before)
	for _, suffix := range []string{"-wal", "-shm", "-journal"} {
		if _, err := os.Lstat(path + suffix); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("unexpected source sidecar %s: %v", suffix, err)
		}
	}
}

func assertSameBytes(t *testing.T, path string, before []byte) {
	t.Helper()
	if !bytes.Equal(readFile(t, path), before) {
		t.Fatalf("source bytes changed: %s", filepath.Base(path))
	}
}

func assertNoEntries(t *testing.T, path string) {
	t.Helper()
	entries, err := os.ReadDir(path)
	if err != nil || len(entries) != 0 {
		t.Fatalf("directory retained entries: %v, %v", entries, err)
	}
}

func scalar[T comparable](t *testing.T, db *sql.DB, query string, args ...any) T {
	t.Helper()
	var value T
	if err := db.QueryRow(query, args...).Scan(&value); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
	return value
}

func assertScalar[T comparable](t *testing.T, db *sql.DB, query string, want T, args ...any) {
	t.Helper()
	if got := scalar[T](t, db, query, args...); got != want {
		t.Fatalf("%s: got %v, want %v", query, got, want)
	}
}
