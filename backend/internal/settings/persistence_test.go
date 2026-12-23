package settings_test

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func TestSQLiteSettingsSurviveMissingCorruptAndStaleJSON(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "settings.json")
	db, err := sqlite.Open(filepath.Join(dir, "data.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	repo := sqlite.NewConfigurationRepository(db)
	store := settings.NewStore(path)
	want := settings.Default()
	want.Currency = "SGD"
	want.Timezone = "Asia/Singapore"
	want.Appearance = settings.AppearanceDark
	want.CoinGeckoAPIKey = "gecko-private"
	want.AutoGenerateReports, want.AutoUpdateReports = true, true
	if err := store.Attach(repo); err != nil {
		t.Fatal(err)
	}
	if err := store.Save(want); err != nil {
		t.Fatal(err)
	}
	stale := settings.NewStore(filepath.Join(dir, "stale.json"))
	if err := stale.Save(want); err != nil {
		t.Fatal(err)
	}
	staleJSON, err := os.ReadFile(stale.Path)
	if err != nil {
		t.Fatal(err)
	}
	got, err := store.Load()
	if err != nil || got != want {
		t.Fatal("settings did not round trip", err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"currency", "timezone", "api_key", "fx_provider", "auto_generate_reports", "auto_update_reports"} {
		if strings.Contains(string(raw), key) {
			t.Fatalf("JSON contains durable field %s", key)
		}
	}
	for _, corrupt := range []bool{false, true} {
		if corrupt {
			err = os.WriteFile(path, []byte("broken"), 0600)
		} else {
			err = os.Remove(path)
		}
		if err != nil {
			t.Fatal(err)
		}
		reopened := settings.NewStore(path)
		if err := reopened.Attach(repo); err != nil {
			t.Fatal(err)
		}
		got, err = reopened.Load()
		if err != nil {
			t.Fatal(err)
		}
		expected := want
		expected.Appearance = settings.Default().Appearance
		if got != expected {
			t.Fatal("durable settings changed after JSON loss")
		}
		if _, err := os.Stat(path); err != nil {
			t.Fatal("JSON not rebuilt", err)
		}
	}
	got.CoinGeckoAPIKey = ""
	if err := store.Save(got); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, staleJSON, 0600); err != nil {
		t.Fatal(err)
	}
	reopened := settings.NewStore(path)
	if err := reopened.Attach(repo); err != nil {
		t.Fatal(err)
	}
	got, err = reopened.Load()
	if err != nil || got.CoinGeckoAPIKey != "" {
		t.Fatal("stale JSON resurrected revoked key", err)
	}
}

func TestAttachFailureRetainsPreferencesFile(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "settings.json")
	store := settings.NewStore(path)
	value := settings.Default()
	value.CoinGeckoAPIKey = "private-token"
	if err := store.Save(value); err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(path)
	db, err := sqlite.Open(filepath.Join(dir, "data.db"))
	if err != nil {
		t.Fatal(err)
	}
	repo := sqlite.NewConfigurationRepository(db)
	db.Close()
	if err := store.Attach(repo); err == nil {
		t.Fatal("expected closed database error")
	}
	after, _ := os.ReadFile(path)
	if string(after) != string(before) {
		t.Fatal("failed attach changed preferences")
	}
}

func TestAttachDoesNotImportSettingsFromAnOlderApp(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "preferences.json")
	original := []byte(`{"schema_version":1,"appearance":"dark","currency":"CNY","coingecko_api_key":"retired-key","r2_access_key":"retired-cloud-key"}`)
	if err := os.WriteFile(path, original, 0o600); err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.Open(filepath.Join(dir, "ledger.sqlite3"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	repo := sqlite.NewConfigurationRepository(db)
	store := settings.NewStore(path)
	if err := store.Attach(repo); err != nil {
		t.Fatal(err)
	}
	got, status, err := store.LoadWithStatus()
	if err != nil || got != settings.Default() || status != settings.LoadStatusIncompatible {
		t.Fatalf("settings = %+v, status %v, %v", got, status, err)
	}
	after, err := os.ReadFile(path)
	if err != nil || string(after) != string(original) {
		t.Fatalf("incompatible preferences changed: %v", err)
	}
	raw, found, err := repo.LoadConfiguration("settings")
	if err != nil || !found || strings.Contains(string(raw), "retired") || strings.Contains(string(raw), "r2_access_key") {
		t.Fatalf("settings imported retired configuration: %q, %v", raw, err)
	}
}
