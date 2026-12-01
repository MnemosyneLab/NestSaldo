package settings

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/version"
)

func TestNativePathsUseDedicatedApplicationDirectory(t *testing.T) {
	t.Setenv(DatabasePathEnv, "")
	t.Setenv(SettingsPathEnv, "")
	originalLedger := filepath.Join(t.TempDir(), "old.db")
	t.Setenv("NESTWORTH_DATABASE_PATH", originalLedger)
	t.Setenv("NESTWORTH_SETTINGS_PATH", originalLedger)
	config, err := os.UserConfigDir()
	if err != nil {
		t.Fatal(err)
	}
	wantDir := filepath.Join(config, version.AppID)
	database, err := DefaultDatabasePath()
	if err != nil || database != filepath.Join(wantDir, "ledger.sqlite3") {
		t.Fatalf("database = %q, %v", database, err)
	}
	store, err := DefaultStore()
	if err != nil || store.Path != filepath.Join(wantDir, "preferences.json") {
		t.Fatalf("settings = %v, %v", store, err)
	}

	override := filepath.Join(t.TempDir(), "synthetic.sqlite3")
	t.Setenv(DatabasePathEnv, override)
	if got, err := DefaultDatabasePath(); err != nil || got != override {
		t.Fatalf("database override = %q, %v", got, err)
	}
}
