package sqlite_test

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func reportLedger(t *testing.T) (*sqlite.DB, *sqlite.Repository, domain.WealthReportCandidate) {
	t.Helper()
	db, err := sqlite.Open(filepath.Join(t.TempDir(), "synthetic.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	_, err = db.SQL.Exec(`
		INSERT INTO households(id,name,base_currency,created_at,updated_at)
		VALUES('00000000-0000-4000-8000-000000000001','Synthetic','CNY','2026-10-01T00:00:00Z','2026-10-01T00:00:00Z');
		INSERT INTO history_origins(id,household_id,timezone,started_at,created_at)
		VALUES('00000000-0000-4000-8000-000000004001','00000000-0000-4000-8000-000000000001','UTC','2026-10-01T00:00:00Z','2026-10-01T00:00:00Z')`)
	if err != nil {
		t.Fatal(err)
	}
	r := sqlite.NewRepository(db)
	source, err := r.WealthReportSource(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	return db, r, domain.WealthReportCandidate{
		Key: "month/2026-10", Source: source,
		GeneratedAt: time.Date(2026, 11, 1, 1, 2, 3, 400, time.UTC),
		Summary:     []byte(`{"net":"123.4567","currency":"CNY"}`),
		Content:     []byte(`{"prices":[{"symbol":"synthetic","amount":"123.4567"}]}`),
	}
}

func requireReportCode(t *testing.T, err error, want domain.ErrorCode) {
	t.Helper()
	var d *domain.Error
	if !errors.As(err, &d) || d.Code != want {
		t.Fatalf("want %s, got %v", want, err)
	}
}

func publishReport(t *testing.T, r *sqlite.Repository, c domain.WealthReportCandidate, version int, changed bool) domain.WealthReportRecord {
	t.Helper()
	record, err := r.PublishWealthReport(t.Context(), c)
	if err != nil || record.Stale || record.Changed != changed || record.Version != version || !record.VerifiedAt.Equal(c.GeneratedAt) || !bytes.Equal(record.Content, c.Content) {
		t.Fatalf("publish %s: version=%d changed=%t stale=%t error=%v", c.Key, record.Version, record.Changed, record.Stale, err)
	}
	return record
}

func TestWealthReportArchiveVersions(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	if list, err := r.ListWealthReports(ctx); err != nil || len(list) != 0 {
		t.Fatalf("initial list %v: %v", list, err)
	}
	original := publishReport(t, r, c, 1, true)
	publishReport(t, r, c, 1, false)
	c.GeneratedAt = c.GeneratedAt.Add(time.Minute)
	v := publishReport(t, r, c, 1, false)
	if !v.GeneratedAt.Equal(original.GeneratedAt) {
		t.Fatal("revalidation changed generation time")
	}
	c.Content = []byte(`{"prices":[],"missing":true}`)
	publishReport(t, r, c, 2, true)
	old, err := r.ReadWealthReport(ctx, c.Key, 1)
	if err != nil || !old.Stale || !bytes.Equal(old.Content, original.Content) {
		t.Fatalf("old version changed: %v", err)
	}
	c.Summary = []byte(`{"quality":"partial"}`)
	publishReport(t, r, c, 3, true)
	c.Content = original.Content
	v = publishReport(t, r, c, 4, true)
	if !slices.Equal(v.Versions, []int{4, 3, 2}) {
		t.Fatalf("retention %v", v.Versions)
	}
	_, err = r.ReadWealthReport(ctx, c.Key, 1)
	requireReportCode(t, err, domain.ErrNotFound)
	var bodies int
	if err = db.SQL.QueryRow("SELECT COUNT(*) FROM app_configuration WHERE key GLOB 'wealth.report.v1.body.*'").Scan(&bodies); err != nil || bodies != 3 {
		t.Fatalf("retained bodies=%d: %v", bodies, err)
	}
	if err = db.Verify(ctx); err != nil {
		t.Fatal(err)
	}
}

func TestWealthReportArchiveStalePublicationAndReopen(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	publishReport(t, r, c, 1, true)
	other := c
	other.Key = "week/monday/2026-10-12"
	publishReport(t, r, other, 1, true)
	list, err := r.ListWealthReports(ctx)
	if err != nil || len(list) != 2 || list[0].Stale || list[1].Stale || list[0].Content != nil || list[1].Content != nil {
		t.Fatalf("list loaded bodies or publication invalidated sibling: %v", err)
	}
	// Simulate a second writer changing an input between capture and publish.
	second, err := sqlite.OpenExisting(db.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer second.Close()
	if _, err = second.SQL.Exec("UPDATE households SET name='Synthetic corrected'"); err != nil {
		t.Fatal(err)
	}
	_, err = r.PublishWealthReport(ctx, c)
	requireReportCode(t, err, domain.ErrConflict)
	c.Source, err = r.WealthReportSource(ctx)
	if err != nil || c.Source == other.Source {
		t.Fatalf("unchanged source: %v", err)
	}
	// Advancing the journal floor must not acknowledge still-stale reports.
	if err = db.PruneFinancialSourceChanges(ctx, c.Source.HouseholdID.String(), c.Source.Revision); err != nil {
		t.Fatal(err)
	}
	publishReport(t, r, c, 1, false)
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := sqlite.OpenExisting(db.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	r = sqlite.NewRepository(reopened)
	list, err = r.ListWealthReports(ctx)
	if err != nil || len(list) != 2 {
		t.Fatalf("missing reports after reopening: %v", err)
	}
	for _, item := range list {
		if item.Stale != (item.Key == other.Key) || item.Version != 1 {
			t.Fatalf("wrong freshness after reopen: %s %v", item.Key, item.Stale)
		}
	}
	// Other configuration writes must not get folded into the report anchor.
	if err = sqlite.NewConfigurationRepository(reopened).SaveConfiguration("synthetic.setting", []byte("1")); err != nil {
		t.Fatal(err)
	}
	_, err = r.PublishWealthReport(ctx, c)
	requireReportCode(t, err, domain.ErrConflict)
}

func TestWealthReportArchiveRollbackAndIntegrity(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	original := publishReport(t, r, c, 1, true)
	if _, err := db.SQL.Exec(`CREATE TRIGGER synthetic_change AFTER UPDATE ON app_configuration
		WHEN NEW.key='wealth.report.v1.source' BEGIN UPDATE households SET name='Synthetic unexpected'; END`); err != nil {
		t.Fatal(err)
	}
	c.Content = []byte(`{"next":true}`)
	_, err := r.PublishWealthReport(ctx, c)
	requireReportCode(t, err, domain.ErrIntegrity)
	record, err := r.ReadWealthReport(ctx, c.Key, 0)
	if err != nil || record.Version != 1 || record.Stale || !bytes.Equal(record.Content, original.Content) {
		t.Fatalf("publication failed to roll back: %v", err)
	}
	if _, err = db.SQL.Exec("DROP TRIGGER synthetic_change"); err != nil {
		t.Fatal(err)
	}
	publishReport(t, r, c, 2, true)
	if _, err = db.SQL.Exec(`UPDATE app_configuration SET value='{}' WHERE key GLOB 'wealth.report.v1.body.*.2'`); err != nil {
		t.Fatal(err)
	}
	_, err = r.ReadWealthReport(ctx, c.Key, 0)
	requireReportCode(t, err, domain.ErrIntegrity)
	c.Source, err = r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	_, err = r.PublishWealthReport(ctx, c)
	requireReportCode(t, err, domain.ErrIntegrity)
	c.Content = []byte("null")
	_, err = r.PublishWealthReport(ctx, c)
	requireReportCode(t, err, domain.ErrValidation)
}

func TestReconciliationPlanReportCheckpoint(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	household := c.Source.HouseholdID.String()
	preview := func(id string) error {
		return r.SaveReconciliationPlan(ctx, household, "session", id, []byte(`{"action":"pause"}`))
	}
	if err := preview("before-first-report"); err != nil {
		t.Fatal(err)
	}
	// An archive containing only an anchor is invalid for backup.
	if err := db.VerifyWealthReportArchive(ctx); err != nil {
		t.Fatal(err)
	}
	var err error
	c.Source, err = r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	publishReport(t, r, c, 1, true)
	if _, err := db.SQL.ExecContext(ctx, `CREATE TRIGGER unexpected_plan_write AFTER INSERT ON app_configuration
		WHEN NEW.key GLOB 'reconciliation.desktop.*' BEGIN UPDATE households SET name='Unexpected'; END`); err != nil {
		t.Fatal(err)
	}
	requireReportCode(t, preview("guarded"), domain.ErrIntegrity)
	_, err = r.LoadReconciliationPlan(ctx, household, "session", "guarded")
	requireReportCode(t, err, domain.ErrStalePreview)
	if _, err := db.SQL.ExecContext(ctx, "DROP TRIGGER unexpected_plan_write"); err != nil {
		t.Fatal(err)
	}
	if err := preview("guarded"); err != nil {
		t.Fatal(err)
	}
	requireReportCode(t, preview("guarded"), domain.ErrConflict)
	if source, err := r.WealthReportSource(ctx); err != nil || source != c.Source {
		t.Fatalf("preview or failed registration changed report inputs: %+v %v", source, err)
	}
	// Even a lookalike configuration write outside the verified transaction
	// must invalidate reports and conflict with captured publication tokens.
	if err := sqlite.NewConfigurationRepository(db).SaveConfiguration("reconciliation.desktop.other", []byte("1")); err != nil {
		t.Fatal(err)
	}
	if err := preview("after-unrelated-write"); err != nil {
		t.Fatal(err)
	}
	_, err = r.PublishWealthReport(ctx, c)
	requireReportCode(t, err, domain.ErrConflict)
	rows, err := r.ListWealthReports(ctx)
	if err != nil || len(rows) != 1 || !rows[0].Stale || rows[0].Impact != (domain.WealthReportImpact{}) {
		t.Fatalf("unrelated write was masked: %+v %v", rows, err)
	}
}

func TestWealthReportArchiveNativeBackupRestore(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	publishReport(t, r, c, 1, true)
	dir := t.TempDir()
	snapshot := filepath.Join(dir, "synthetic-snapshot.db")
	if err := db.SnapshotTo(ctx, snapshot); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(snapshot)
	if err != nil {
		t.Fatal(err)
	}
	prefs := []byte("{}")
	pkg := backup.Package{Database: data, Settings: prefs, Manifest: backup.NewManifest(c.GeneratedAt, data, prefs, sqlite.EntityCounts{Households: 1})}
	path := filepath.Join(dir, "synthetic"+backup.FileExt)
	if err = backup.WritePackage(path, pkg); err != nil {
		t.Fatal(err)
	}
	pkg, err = backup.ReadPackage(path)
	if err != nil {
		t.Fatal(err)
	}
	// A newer local report must not leak into the restored archive.
	other := c
	other.Content = []byte(`{"next":true}`)
	publishReport(t, r, other, 2, true)
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	if err = backup.InstallRestore(ctx, db.Path, pkg, nil, backup.RestoreClasses{}, c.GeneratedAt); err != nil {
		t.Fatal(err)
	}
	if err = backup.ReconcileOnStartup(db.Path, nil); err != nil {
		t.Fatal(err)
	}
	restored, err := sqlite.OpenExisting(db.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer restored.Close()
	r = sqlite.NewRepository(restored)
	record, err := r.ReadWealthReport(ctx, c.Key, 0)
	if err != nil || !record.Stale || !slices.Equal(record.Versions, []int{1}) || !bytes.Equal(record.Content, c.Content) {
		t.Fatalf("bad restored archive: %+v %v", record, err)
	}
	_, err = r.PublishWealthReport(ctx, c)
	requireReportCode(t, err, domain.ErrConflict)
	c.Source, err = r.WealthReportSource(ctx)
	if err != nil || c.Source.Epoch == other.Source.Epoch {
		t.Fatalf("old source epoch after restore: %v", err)
	}
	publishReport(t, r, c, 1, false)
}

func TestWealthReportImpactEvidenceAndFallback(t *testing.T) {
	// Direct writes exercise both sides of a timestamp change and the same
	// trigger journal seen by management, batch and MCP writes.
	const quote = `INSERT INTO fx_quotes(id, household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at)
	SELECT '00000000-0000-4000-8000-000000004002',id,'SGD','CNY','5','manual','manual','2026-11-09T00:00:00Z','2026-11-09T00:00:00Z' FROM households`
	for _, tc := range []struct{ name, change, want string }{
		{"contiguous", "", "2026-11-09"},
		{"moved later", `UPDATE fx_quotes SET quoted_at='2026-11-10T03:00:00Z'`, "2026-11-09"},
		{"moved earlier", `UPDATE fx_quotes SET quoted_at='2026-10-29T03:00:00Z'`, "2026-10-29"},
		{"removed", `DELETE FROM fx_quotes`, "2026-11-09"},
		{"provider data", `UPDATE fx_quotes SET source_kind='provider'`, ""},
		{"missing timestamp", `UPDATE financial_source_changes SET new_effective_at=NULL WHERE source_table='fx_quotes'`, ""},
		{"source gap", `DELETE FROM financial_source_changes WHERE source_table='fx_quotes'; UPDATE fx_quotes SET rate='5.1'`, ""},
		{"journal floor", `UPDATE financial_source_revision SET journal_floor=revision`, ""},
		{"configuration", `INSERT INTO app_configuration(key,value) VALUES('synthetic.setting','true')`, ""},
		{"resolver changed", `UPDATE history_snapshot_state SET resolver_policy_version='next',input_generation=input_generation+1`, ""},
		{"unpaired rebuild", `UPDATE history_snapshot_state SET input_generation=input_generation+1; UPDATE history_snapshot_state SET input_generation=input_generation+1`, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			db, r, c := reportLedger(t)
			exec := func(stmt string) {
				t.Helper()
				if _, err := db.SQL.ExecContext(ctx, stmt); err != nil {
					t.Fatal(err)
				}
			}
			exec(`INSERT INTO history_snapshot_state(household_id,updated_at,resolver_policy_version) SELECT id,updated_at,'v1' FROM households`)
			var err error
			c.Source, err = r.WealthReportSource(ctx)
			if err != nil {
				t.Fatal(err)
			}
			publishReport(t, r, c, 1, true)
			sibling := c
			sibling.Key = "year/2026"
			publishReport(t, r, sibling, 1, true)
			exec(quote)
			if tc.change != "" {
				exec(tc.change)
			}
			check := func() {
				t.Helper()
				record, err := r.ReadWealthReport(ctx, sibling.Key, 0)
				if err != nil || !record.Stale || record.Impact != (domain.WealthReportImpact{FX: tc.want}) {
					t.Fatalf("stale=%t impact=%+v, want FX %q: %v", record.Stale, record.Impact, tc.want, err)
				}
			}
			check()
			// Even a later date cannot authorize publishing old inputs.
			_, err = r.PublishWealthReport(ctx, c)
			requireReportCode(t, err, domain.ErrConflict)
			c.Source, err = r.WealthReportSource(ctx)
			if err != nil {
				t.Fatal(err)
			}
			publishReport(t, r, c, 1, false)
			check()
			// Stored impact survives both report-only writes and removal
			// of journal rows that were already checked at publication.
			if err := db.PruneFinancialSourceChanges(ctx, c.Source.HouseholdID.String(), c.Source.Revision); err != nil {
				t.Fatal(err)
			}
			check()
			exec(`UPDATE fx_quotes SET quoted_at='2026-11-30T03:00:00Z'`)
			check()
		})
	}
}

func TestWealthReportArchiveRejectsDamagedBackupBeforeSwap(t *testing.T) {
	for _, tc := range []struct{ name, damage string }{
		{"invalid index", `UPDATE app_configuration SET value='{}' WHERE key GLOB 'wealth.report.v1.index.*'`},
		{"missing body", `DELETE FROM app_configuration WHERE key GLOB 'wealth.report.v1.body.*.2'`},
		{"damaged older version", `UPDATE app_configuration SET value='{}' WHERE key GLOB 'wealth.report.v1.body.*.1'`},
		{"orphan body", `DELETE FROM app_configuration WHERE key GLOB 'wealth.report.v1.index.*'`},
		{"missing checkpoint", `DELETE FROM app_configuration WHERE key='wealth.report.v1.source'`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			db, r, c := reportLedger(t)
			publishReport(t, r, c, 1, true)
			c.Content = []byte(`{"next":true}`)
			publishReport(t, r, c, 2, true)
			if err := db.VerifyWealthReportArchive(ctx); err != nil {
				t.Fatal(err)
			}
			if _, err := db.SQL.ExecContext(ctx, tc.damage); err != nil {
				t.Fatal(err)
			}
			dir := t.TempDir()
			snapshot := filepath.Join(dir, "snapshot.db")
			if err := db.SnapshotTo(ctx, snapshot); err != nil {
				t.Fatal(err)
			}
			_, _, err := backup.NewRuntime().InspectDatabase(ctx, snapshot)
			requireReportCode(t, err, domain.ErrBackupIntegrityFailed)
			requireReportCode(t, backup.VerifyExtractedDatabase(ctx, snapshot), domain.ErrBackupIntegrityFailed)
			data, err := os.ReadFile(snapshot)
			if err != nil {
				t.Fatal(err)
			}
			// The package digest itself is valid. The archive inside it is not.
			prefs := []byte("{}")
			pkg := backup.Package{Database: data, Settings: prefs, Manifest: backup.NewManifest(c.GeneratedAt, data, prefs, sqlite.EntityCounts{Households: 1})}
			live := filepath.Join(dir, "live.db")
			original := []byte("preserve this file")
			if err = os.WriteFile(live, original, 0600); err != nil {
				t.Fatal(err)
			}
			err = backup.InstallRestore(ctx, live, pkg, nil, backup.RestoreClasses{}, c.GeneratedAt)
			requireReportCode(t, err, domain.ErrBackupIntegrityFailed)
			if got, err := os.ReadFile(live); err != nil || !bytes.Equal(got, original) {
				t.Fatalf("existing ledger replaced: %v", err)
			}
		})
	}
}

func TestWealthReportArchiveFoldedConfigurationWrites(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO history_snapshot_state(household_id,updated_at,resolver_policy_version) SELECT id,updated_at,'v1' FROM households`); err != nil {
		t.Fatal(err)
	}
	cfg := sqlite.NewConfigurationRepository(db)
	store := settings.NewStore(filepath.Join(t.TempDir(), "prefs.json"))
	if err := store.Attach(cfg); err != nil {
		t.Fatal(err)
	}
	var err error
	c.Source, err = r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	publishReport(t, r, c, 1, true)
	// Record a dated manual FX quote so saved.Changes holds a proven impact.
	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO fx_quotes(id, household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at)
		SELECT '00000000-0000-4000-8000-000000004010',id,'SGD','CNY','5','manual','manual','2026-11-09T00:00:00Z','2026-11-09T00:00:00Z' FROM households`); err != nil {
		t.Fatal(err)
	}
	// Publish a second report after the FX quote; this establishes a fresh
	// report AND folds the FX impact into saved.Changes for the first report.
	fresh := c
	fresh.Key = "month/2026-11"
	fresh.Source, err = r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	publishReport(t, r, fresh, 1, true)
	sourceBefore, err := r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	// Non-financial configuration writes must fold without invalidating fresh
	// reports or wiping saved.Changes for older reports.
	for _, op := range []struct {
		name string
		fn   func() error
	}{
		{"mcp.operation insert", func() error { return cfg.SaveConfiguration("mcp.operation.op1", []byte(`{"id":"op1","status":"pending"}`)) }},
		{"mcp.operation update", func() error { return cfg.SaveConfiguration("mcp.operation.op1", []byte(`{"id":"op1","status":"succeeded"}`)) }},
		{"mcp.operation identical", func() error { return cfg.SaveConfiguration("mcp.operation.op1", []byte(`{"id":"op1","status":"succeeded"}`)) }},
		{"mcp.plan insert", func() error { return cfg.SaveConfiguration("mcp.plan.plan1", []byte(`{"id":"plan1","kind":"batch"}`)) }},
		{"mcp.plan update", func() error { return cfg.SaveConfiguration("mcp.plan.plan1", []byte(`{"id":"plan1","kind":"batch","committed":true}`)) }},
		{"mcp.plan delete", func() error { return cfg.DeleteConfiguration("mcp.plan.plan1") }},
		{"mcp.connection insert", func() error { return cfg.SaveConfiguration(settings.MCPConnectionKey, []byte(`{"enabled":true}`)) }},
		{"mcp.connection identical", func() error { return cfg.SaveConfiguration(settings.MCPConnectionKey, []byte(`{"enabled":true}`)) }},
		{"mcp.connection update", func() error { return cfg.SaveConfiguration(settings.MCPConnectionKey, []byte(`{"enabled":false}`)) }},
		{"coingecko api key", func() error {
			prefs, err := store.Load()
			if err != nil {
				return err
			}
			prefs.CoinGeckoAPIKey = "cg-secret-key"
			return store.Save(prefs)
		}},
		{"mcp.operation delete", func() error { return cfg.DeleteConfiguration("mcp.operation.op1") }},
		{"mcp.operation delete missing", func() error { return cfg.DeleteConfiguration("mcp.operation.missing") }},
		{"mcp.connection delete", func() error { return cfg.DeleteConfiguration(settings.MCPConnectionKey) }},
	} {
		if err := op.fn(); err != nil {
			t.Fatalf("%s: %v", op.name, err)
		}
		gotSource, err := r.WealthReportSource(ctx)
		if err != nil || gotSource != sourceBefore {
			t.Fatalf("%s changed report source: got %+v, want %+v (%v)", op.name, gotSource, sourceBefore, err)
		}
		gotFresh, err := r.ReadWealthReport(ctx, fresh.Key, 0)
		if err != nil || gotFresh.Stale {
			t.Fatalf("%s invalidated fresh report: stale=%t err=%v", op.name, gotFresh.Stale, err)
		}
		gotOld, err := r.ReadWealthReport(ctx, c.Key, 0)
		if err != nil || !gotOld.Stale || gotOld.Impact != (domain.WealthReportImpact{FX: "2026-11-09"}) {
			t.Fatalf("%s damaged impact chain: stale=%t impact=%+v err=%v", op.name, gotOld.Stale, gotOld.Impact, err)
		}
	}
	// A valuation-affecting settings edit must NOT fold.
	prefs, err := store.Load()
	if err != nil {
		t.Fatal(err)
	}
	prefs.QuoteCacheTTL = settings.QuoteCacheTTL1h
	if err := store.Save(prefs); err != nil {
		t.Fatal(err)
	}
	gotFresh, err := r.ReadWealthReport(ctx, fresh.Key, 0)
	if err != nil || !gotFresh.Stale || gotFresh.Impact != (domain.WealthReportImpact{}) {
		t.Fatalf("valuation settings edit was mistakenly folded: stale=%t impact=%+v err=%v", gotFresh.Stale, gotFresh.Impact, err)
	}
}

func TestPruneMCPStateFoldsReportAnchorAndPreservesActiveRows(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO history_snapshot_state(household_id,updated_at,resolver_policy_version) SELECT id,updated_at,'v1' FROM households`); err != nil {
		t.Fatal(err)
	}
	cfg := sqlite.NewConfigurationRepository(db)
	var err error
	c.Source, err = r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	publishReport(t, r, c, 1, true)
	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO fx_quotes(id, household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at)
		SELECT '00000000-0000-4000-8000-000000004011',id,'SGD','CNY','5','manual','manual','2026-11-09T00:00:00Z','2026-11-09T00:00:00Z' FROM households`); err != nil {
		t.Fatal(err)
	}
	fresh := c
	fresh.Key = "month/2026-11"
	fresh.Source, err = r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	publishReport(t, r, fresh, 1, true)

	now := time.Date(2026, 12, 24, 12, 0, 0, 0, time.UTC)
	// Expired direct plan, expired reconciliation_session plan, active plan, within-grace plan.
	plans := map[string]string{
		"mcp.plan.expired-batch":   `{"id":"p1","expiresAt":"2026-12-24T10:00:00Z"}`,
		"mcp.plan.expired-session": `{"id":"p2","type":"reconciliation_session","plan":{"expiresAt":"2026-12-24T09:00:00Z"}}`,
		"mcp.plan.grace":           `{"id":"p3","expiresAt":"2026-12-24T11:30:00Z"}`,
		"mcp.plan.active":          `{"id":"p4","expiresAt":"2026-12-24T12:10:00Z"}`,
	}
	for k, v := range plans {
		if err := cfg.SaveConfiguration(k, []byte(v)); err != nil {
			t.Fatal(err)
		}
	}
	// Even when all receipts are older than seven days, keep the newest 20.
	for i := 0; i < 25; i++ {
		key := fmt.Sprintf("mcp.operation.done-%02d", i)
		ts := now.Add(-8*24*time.Hour + time.Duration(i)*time.Minute).Format(time.RFC3339Nano)
		val := fmt.Sprintf(`{"id":"done-%02d","tool":"t","status":"succeeded","createdAt":%q}`, i, ts)
		if err := cfg.SaveConfiguration(key, []byte(val)); err != nil {
			t.Fatal(err)
		}
	}
	for _, st := range []string{"pending", "unknown"} {
		val := fmt.Sprintf(`{"id":"%s","tool":"t","status":%q,"createdAt":"2026-01-01T00:00:00Z"}`, st, st)
		if err := cfg.SaveConfiguration("mcp.operation."+st, []byte(val)); err != nil {
			t.Fatal(err)
		}
	}
	sourceBefore, err := r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	deleted, err := cfg.PruneMCPState(now, 20)
	if err != nil {
		t.Fatal(err)
	}
	// Expect 2 expired plans + 5 excess completed operations = 7 deleted rows.
	if deleted != 7 {
		t.Fatalf("PruneMCPState deleted = %d, want 7", deleted)
	}
	gotSource, err := r.WealthReportSource(ctx)
	if err != nil || gotSource != sourceBefore {
		t.Fatalf("PruneMCPState changed report source: got %+v, want %+v (%v)", gotSource, sourceBefore, err)
	}
	gotFresh, err := r.ReadWealthReport(ctx, fresh.Key, 0)
	if err != nil || gotFresh.Stale {
		t.Fatalf("PruneMCPState invalidated fresh report: stale=%t err=%v", gotFresh.Stale, err)
	}
	gotOld, err := r.ReadWealthReport(ctx, c.Key, 0)
	if err != nil || !gotOld.Stale || gotOld.Impact != (domain.WealthReportImpact{FX: "2026-11-09"}) {
		t.Fatalf("PruneMCPState damaged impact chain: stale=%t impact=%+v err=%v", gotOld.Stale, gotOld.Impact, err)
	}
	for _, kept := range []string{"mcp.plan.grace", "mcp.plan.active", "mcp.operation.pending", "mcp.operation.unknown", "mcp.operation.done-05", "mcp.operation.done-24"} {
		if _, ok, err := cfg.LoadConfiguration(kept); err != nil || !ok {
			t.Fatalf("expected %s to remain after prune (ok=%t err=%v)", kept, ok, err)
		}
	}
	for _, gone := range []string{"mcp.plan.expired-batch", "mcp.plan.expired-session", "mcp.operation.done-00", "mcp.operation.done-04"} {
		if _, ok, err := cfg.LoadConfiguration(gone); err != nil || ok {
			t.Fatalf("expected %s to be pruned (ok=%t err=%v)", gone, ok, err)
		}
	}
}

func TestWealthReportImpactDelayedDateCorrection(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	exec := func(stmt string) {
		t.Helper()
		if _, err := db.SQL.ExecContext(ctx, stmt); err != nil {
			t.Fatal(err)
		}
	}
	exec(`INSERT INTO history_snapshot_state(household_id,updated_at,resolver_policy_version) SELECT id,updated_at,'v1' FROM households`)
	exec(`INSERT INTO accounts(id,household_id,name,account_type,balance_sheet_role,tracking_mode,default_currency,icon_key,created_at,updated_at)
		SELECT '00000000-0000-4000-8000-000000000020',id,'Bank','bank_account','asset','balance','CNY','bank','2026-10-01T00:00:00Z','2026-10-01T00:00:00Z' FROM households`)
	exec(`INSERT INTO activities(id,household_id,kind,reason,effective_at,effective_local_date,created_at)
		SELECT '00000000-0000-4000-8000-000000000101',id,'cash_in','income','2026-10-05T00:00:00Z','2026-10-05','2026-10-05T00:00:00Z' FROM households`)
	exec(`INSERT INTO account_values(id,account_id,value_kind,amount,currency,effective_at,created_at,projection_kind)
		VALUES('00000000-0000-4000-8000-000000000201','00000000-0000-4000-8000-000000000020','balance','100','CNY','2026-10-05T00:00:00Z','2026-10-05T00:00:00Z','event')`)
	exec(`INSERT INTO account_values(id,account_id,value_kind,amount,currency,effective_at,created_at,projection_kind)
		VALUES('00000000-0000-4000-8000-000000000202','00000000-0000-4000-8000-000000000020','balance','150','CNY','2026-10-10T00:00:00Z','2026-10-10T00:00:00Z','event')`)

	var err error
	c.Source, err = r.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	publishReport(t, r, c, 1, true)
	// Delayed-date correction moves original at D1=2026-10-05 to D2=2026-10-20,
	// with replay projections rewritten on dates in [D1, D2).
	exec(`INSERT INTO activities(id,household_id,kind,reason,effective_at,effective_local_date,created_at,reverses_activity_id,correction_group_id)
		SELECT '00000000-0000-4000-8000-000000000102',id,'reversal','correction','2026-10-20T00:00:00Z','2026-10-20','2026-10-20T00:00:00Z','00000000-0000-4000-8000-000000000101','00000000-0000-4000-8000-000000000301' FROM households`)
	exec(`INSERT INTO activities(id,household_id,kind,reason,effective_at,effective_local_date,created_at,correction_group_id)
		SELECT '00000000-0000-4000-8000-000000000103',id,'cash_in','income','2026-10-20T00:00:00Z','2026-10-20','2026-10-20T00:00:00Z','00000000-0000-4000-8000-000000000301' FROM households`)
	exec(`INSERT INTO activity_correction_groups(id,household_id,original_activity_id,replacement_activity_id,created_at)
		SELECT '00000000-0000-4000-8000-000000000301',id,'00000000-0000-4000-8000-000000000101','00000000-0000-4000-8000-000000000103','2026-10-20T00:00:00Z' FROM households`)
	exec(`UPDATE account_values SET amount='50', projection_kind='replay' WHERE id='00000000-0000-4000-8000-000000000202'`)
	exec(`UPDATE account_values SET amount='0', projection_kind='replay' WHERE id='00000000-0000-4000-8000-000000000201'`)

	got, err := r.ReadWealthReport(ctx, c.Key, 0)
	if err != nil || !got.Stale || got.Impact != (domain.WealthReportImpact{Activity: "2026-10-05"}) {
		t.Fatalf("delayed-date correction lost impact chain: stale=%t impact=%+v err=%v", got.Stale, got.Impact, err)
	}
	// A replay projection earlier than D1 must still fall back to unverified.
	exec(`INSERT INTO account_values(id,account_id,value_kind,amount,currency,effective_at,created_at,projection_kind)
		VALUES('00000000-0000-4000-8000-000000000203','00000000-0000-4000-8000-000000000020','balance','10','CNY','2026-10-02T00:00:00Z','2026-10-02T00:00:00Z','replay')`)
	got, err = r.ReadWealthReport(ctx, c.Key, 0)
	if err != nil || !got.Stale || got.Impact != (domain.WealthReportImpact{}) {
		t.Fatalf("projection earlier than D1 was not rejected: stale=%t impact=%+v err=%v", got.Stale, got.Impact, err)
	}
}

func TestWealthReportIndexesBatchedQuery(t *testing.T) {
	ctx := t.Context()
	_, r, c := reportLedger(t)
	publishReport(t, r, c, 1, true)
	second := c
	second.Key = "month/2026-11"
	publishReport(t, r, second, 1, true)

	empty, err := r.WealthReportIndexes(ctx, nil)
	if err != nil || len(empty) != 0 {
		t.Fatalf("empty keys: %+v %v", empty, err)
	}
	got, err := r.WealthReportIndexes(ctx, []string{c.Key, "month/2026-09", second.Key, c.Key})
	if err != nil || len(got) != 2 || got[c.Key].Version != 1 || got[second.Key].Version != 1 {
		t.Fatalf("batched indexes mismatch: %+v %v", got, err)
	}
}

func TestBackupVerificationPreservesContextCancellation(t *testing.T) {
	ctx := t.Context()
	db, r, c := reportLedger(t)
	publishReport(t, r, c, 1, true)
	snapshot := filepath.Join(t.TempDir(), "snapshot.db")
	if err := db.SnapshotTo(ctx, snapshot); err != nil {
		t.Fatal(err)
	}
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if _, _, err := backup.NewRuntime().InspectDatabase(canceled, snapshot); !errors.Is(err, context.Canceled) {
		t.Fatalf("InspectDatabase masked context.Canceled: %v", err)
	}
	if err := backup.VerifyExtractedDatabase(canceled, snapshot); !errors.Is(err, context.Canceled) {
		t.Fatalf("VerifyExtractedDatabase masked context.Canceled: %v", err)
	}
	expired, cancelDeadline := context.WithDeadline(ctx, time.Now().Add(-time.Second))
	defer cancelDeadline()
	if _, _, err := backup.NewRuntime().InspectDatabase(expired, snapshot); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("InspectDatabase masked context.DeadlineExceeded: %v", err)
	}
}
