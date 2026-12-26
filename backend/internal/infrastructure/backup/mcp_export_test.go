package backup

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/mcpserver"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func exportLedger(t *testing.T) (*sqlite.DB, *application.Service) {
	t.Helper()
	live := filepath.Join(t.TempDir(), "ledger.sqlite3")
	if err := os.WriteFile(live, recoveryDatabase(t, "Synthetic"), 0600); err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.OpenExisting(live)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	app := application.NewService(sqlite.NewRepository(db))
	app.SetLiveDatabasePath(live)
	app.SetBackup(NewRuntime())
	return db, app
}

func TestBackupRemovesOnlyHostAuthorization(t *testing.T) {
	for _, tc := range []struct {
		name                         string
		authorized, enabled, pending bool
	}{
		{"enabled", true, true, false},
		{"paused", true, false, true},
		{"never-configured", false, false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			db, app := exportLedger(t)
			cfg := sqlite.NewConfigurationRepository(db)
			store := settings.NewStore(filepath.Join(t.TempDir(), "preferences.json"))
			if err := store.Attach(cfg); err != nil {
				t.Fatal(err)
			}
			prefs := settings.Default()
			prefs.CoinGeckoAPIKey = "synthetic-provider-key"
			if err := store.Save(prefs); err != nil {
				t.Fatal(err)
			}
			presentation, err := settings.PresentationJSON(prefs)
			if err != nil {
				t.Fatal(err)
			}
			token := strings.Repeat("ab42", 16)
			var grant []byte
			if tc.authorized {
				grant, err = jsoncodec.Marshal(mcpserver.Config{
					Enabled: tc.enabled, Mode: mcpserver.ReadWrite, Port: 39107,
					InstanceID: "00000000-0000-4000-8000-000000005001", Token: token,
				})
				if err != nil {
					t.Fatal(err)
				}
				if err := cfg.SaveConfiguration(settings.MCPConnectionKey, grant); err != nil {
					t.Fatal(err)
				}
			}
			keep := map[string]string{
				"mcp.operation.00000000-0000-4000-8000-000000005002": `{"id":"00000000-0000-4000-8000-000000005002","tool":"create_group","status":"succeeded","result":{"name":"Synthetic"},"createdAt":"2026-10-01T12:00:00Z"}`,
				"mcp.plan.00000000-0000-4000-8000-000000005003":      `{"kind":"batch","id":"00000000-0000-4000-8000-000000005003"}`,
			}
			for key, payload := range keep {
				if err := cfg.SaveConfiguration(key, []byte(payload)); err != nil {
					t.Fatal(err)
				}
			}
			if _, err := db.SQL.Exec(`INSERT INTO history_snapshot_state(household_id,updated_at,resolver_policy_version) SELECT id,updated_at,'v1' FROM households`); err != nil {
				t.Fatal(err)
			}
			repo := sqlite.NewRepository(db)
			source, err := repo.WealthReportSource(ctx)
			if err != nil {
				t.Fatal(err)
			}
			candidate := domain.WealthReportCandidate{Key: "month/2026-10", Source: source,
				GeneratedAt: time.Date(2026, 11, 1, 10, 0, 0, 0, time.UTC),
				Summary:     []byte(`{"net":"12.34"}`), Content: []byte(`{"amount":"12.34"}`)}
			if _, err := repo.PublishWealthReport(ctx, candidate); err != nil {
				t.Fatal(err)
			}
			var impact domain.WealthReportImpact
			if tc.pending {
				if _, err := db.SQL.Exec(`INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at)
					SELECT '00000000-0000-4000-8000-000000004010',id,'SGD','CNY','5','manual','manual','2026-10-09T00:00:00Z','2026-10-09T00:00:00Z' FROM households`); err != nil {
					t.Fatal(err)
				}
				impact.FX = "2026-10-09"
			}
			source, err = repo.WealthReportSource(ctx)
			if err != nil {
				t.Fatal(err)
			}
			archive := filepath.Join(t.TempDir(), "export"+FileExt)
			if _, err := app.CreateBackup(ctx, archive, presentation); err != nil {
				t.Fatal(err)
			}
			pkg, err := ReadPackage(archive)
			if err != nil {
				t.Fatal(err)
			}
			if bytes.Contains(pkg.Database, []byte(token)) || bytes.Contains(pkg.Settings, []byte(token)) ||
				!bytes.Contains(pkg.Database, []byte(prefs.CoinGeckoAPIKey)) || !bytes.Equal(pkg.Settings, presentation) {
				t.Fatal("archive member contents do not match the credential policy")
			}
			if raw, found, err := cfg.LoadConfiguration(settings.MCPConnectionKey); err != nil || found != tc.authorized || !bytes.Equal(raw, grant) {
				t.Fatal("export changed the live grant")
			}
			extracted := filepath.Join(t.TempDir(), "export.db")
			if err := ExtractDatabase(pkg, extracted); err != nil {
				t.Fatal(err)
			}
			exported, err := sqlite.OpenReadOnlyForVerify(extracted)
			if err != nil {
				t.Fatal(err)
			}
			defer exported.Close()
			if _, found, err := sqlite.NewConfigurationRepository(exported).LoadConfiguration(settings.MCPConnectionKey); err != nil || found {
				t.Fatal("export retained a connection")
			}
			for _, check := range []*sqlite.DB{db, exported} {
				r := sqlite.NewRepository(check)
				if got, err := r.WealthReportSource(ctx); err != nil || got != source {
					t.Fatalf("report input changed: %v", err)
				}
				if v, err := r.ReadWealthReport(ctx, candidate.Key, 0); err != nil || v.Stale != tc.pending || v.Impact != impact || !bytes.Equal(v.Content, candidate.Content) {
					t.Fatalf("report contents or pending impact changed: %v", err)
				}
			}
			target := filepath.Join(t.TempDir(), "restored.db")
			if err := InstallRestore(ctx, target, pkg, nil, RestoreClasses{}, time.Now()); err != nil {
				t.Fatal(err)
			}
			if err := ReconcileOnStartup(target, nil); err != nil {
				t.Fatal(err)
			}
			verifyRestoredAuthorization(t, target)
			restored, err := sqlite.OpenExisting(target)
			if err != nil {
				t.Fatal(err)
			}
			defer restored.Close()
			restoredConfig := sqlite.NewConfigurationRepository(restored)
			for key, want := range keep {
				if got, found, err := restoredConfig.LoadConfiguration(key); err != nil || !found || string(got) != want {
					t.Fatalf("lost plan or receipt: %v", err)
				}
			}
			restoredStore := settings.NewStore(filepath.Join(t.TempDir(), "restored.json"))
			if err := restoredStore.Attach(restoredConfig); err != nil {
				t.Fatal(err)
			}
			if p, err := restoredStore.Load(); err != nil || p.CoinGeckoAPIKey != prefs.CoinGeckoAPIKey {
				t.Fatal("provider key did not survive restore")
			}
			// Restore rotates the epoch, so the preserved version must be reverified.
			if v, err := sqlite.NewRepository(restored).ReadWealthReport(ctx, candidate.Key, 0); err != nil || !v.Stale || !bytes.Equal(v.Content, candidate.Content) {
				t.Fatalf("lost report or reused old source epoch: %v", err)
			}
		})
	}
}

// Observe the real private copy before export. A tiny member limit provides a
// deterministic size failure without allocating a gigabyte in the test suite.
type exportProbe struct {
	Runtime
	t                   *testing.T
	cancel              context.CancelFunc
	limit               int64
	prepared, inspected bool
}

func (p *exportProbe) PrepareSnapshot(ctx context.Context, path string) (string, error) {
	p.prepared = true
	dir := filepath.Dir(path)
	info, err := os.Stat(dir)
	if err != nil || info.Mode().Perm()&0077 != 0 || filepath.Dir(dir) != os.TempDir() {
		p.t.Fatal("raw snapshot was not isolated in a private temporary directory")
	}
	if p.cancel != nil {
		p.cancel()
	}
	return p.Runtime.PrepareSnapshot(ctx, path)
}

func (p *exportProbe) MaxPackageBytes() int64 { return p.limit }

func (p *exportProbe) InspectDatabase(ctx context.Context, path string) (application.HouseholdPreview, application.EntityCounts, error) {
	p.inspected = true
	return p.Runtime.InspectDatabase(ctx, path)
}

func TestBackupSnapshotFailureCleanup(t *testing.T) {
	for _, tc := range []string{"canceled", "oversize", "publication-conflict", "bad-anchor"} {
		t.Run(tc, func(t *testing.T) {
			db, app := exportLedger(t)
			cfg := sqlite.NewConfigurationRepository(db)
			if err := cfg.SaveConfiguration(settings.MCPConnectionKey, []byte(`{"token":"synthetic"}`)); err != nil {
				t.Fatal(err)
			}
			scratch, output := t.TempDir(), t.TempDir()
			t.Setenv("TMPDIR", scratch)
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			probe := &exportProbe{t: t, limit: MaxMemberBytes}
			app.SetBackup(probe)
			switch tc {
			case "canceled":
				probe.cancel = cancel
			case "oversize":
				probe.limit = 1
			case "bad-anchor":
				if err := cfg.SaveConfiguration("wealth.report.v1.source", []byte("{}")); err != nil {
					t.Fatal(err)
				}
			}
			dest := filepath.Join(output, "existing"+FileExt)
			if err := os.WriteFile(dest, []byte("original"), 0600); err != nil {
				t.Fatal(err)
			}
			_, err := app.CreateBackup(ctx, dest, nil)
			if err == nil || !probe.prepared || probe.inspected != (tc == "publication-conflict") {
				t.Fatalf("unexpected export stage: prepared=%t inspected=%t err=%v", probe.prepared, probe.inspected, err)
			}
			var de *domain.Error
			if tc == "canceled" && !errors.Is(err, context.Canceled) ||
				tc == "oversize" && (!errors.As(err, &de) || de.Code != domain.ErrBackupInvalidFormat) ||
				tc == "publication-conflict" && (!errors.As(err, &de) || de.Code != domain.ErrConflict) ||
				tc == "bad-anchor" && (!errors.As(err, &de) || de.Code != domain.ErrBackupIntegrityFailed) {
				t.Fatalf("unexpected error: %v", err)
			}
			if entries, err := os.ReadDir(scratch); err != nil || len(entries) != 0 {
				t.Fatalf("snapshot cleanup failed: %v", err)
			}
			if entries, err := os.ReadDir(output); err != nil || len(entries) != 1 || string(restoreFileBytes(t, dest)) != "original" {
				t.Fatalf("destination changed: %v", err)
			}
			if _, found, err := cfg.LoadConfiguration(settings.MCPConnectionKey); err != nil || !found {
				t.Fatal("failed export changed live grant")
			}
		})
	}
}
