package data

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/native"
	preferences "github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/settings"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/appports"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

type memoryDialogs struct {
	save, open string
	replace    bool
}

func (m memoryDialogs) SaveFile(string, string, string, string) (string, error) { return m.save, nil }
func (m memoryDialogs) OpenFile(string, string, string) (string, error)         { return m.open, nil }
func (m memoryDialogs) ConfirmReplace(string) (bool, error)                     { return m.replace, nil }

func TestCreateBackupCancel(t *testing.T) {
	app := apitest.NewService(t)
	service := NewService(app, nil, memoryDialogs{}, native.NoopRefresh{})
	result, err := service.CreateBackup()
	if err != nil {
		t.Fatal(err)
	}
	if !result.Cancelled {
		t.Fatal("empty save path should cancel")
	}
}

func TestLastBackupStatusMissing(t *testing.T) {
	service := NewService(nil, nil, nil, nil)
	status, err := service.LastBackupStatus()
	if err != nil {
		t.Fatal(err)
	}
	if status.Available {
		t.Fatal("expected no backup status")
	}
}

func TestCreateBackupNormalizesFileSuffix(t *testing.T) {
	app := apitest.NewService(t)
	if err := app.CompleteOnboarding(t.Context(), application.OnboardingInput{HouseholdName: "Synthetic save names", BaseCurrency: "USD", MemberNames: []string{"Owner"}}); err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct {
		name, expected string
	}{
		{"NestSaldo Backup 2026-11-30 15-23.nestsaldo-backup", "NestSaldo Backup 2026-11-30 15-23.nestsaldo-backup"},
		{"Synthetic backup", "Synthetic backup.nestsaldo-backup"},
		{"Synthetic.NESTSALDO-BACKUP", "Synthetic.NESTSALDO-BACKUP"},
	} {
		t.Run(test.name, func(t *testing.T) {
			dir := t.TempDir()
			service := NewService(app, nil, memoryDialogs{save: filepath.Join(dir, test.name)}, nil)
			result, err := service.CreateBackup()
			if err != nil || result.Cancelled || result.FileName != test.expected {
				t.Fatalf("backup = %+v, error %v", result, err)
			}
			files, err := os.ReadDir(dir)
			if err != nil || len(files) != 1 || files[0].Name() != test.expected {
				t.Fatalf("unexpected destination files: %v, %v", files, err)
			}
		})
	}
}

func TestCreateBackupRequiresExplicitRepairOfRecoveredPreferences(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "ledger.sqlite3")
	db, err := sqlite.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := application.NewService(sqlite.NewRepository(db))
	appports.Wire(app)
	app.SetLiveDatabasePath(path)
	if err := app.CompleteOnboarding(t.Context(), application.OnboardingInput{
		HouseholdName: "Synthetic recovery", BaseCurrency: "CNY", MemberNames: []string{"Owner"},
	}); err != nil {
		t.Fatal(err)
	}
	store := settings.NewStore(filepath.Join(dir, "preferences.json"))
	if err := store.Attach(sqlite.NewConfigurationRepository(db)); err != nil {
		t.Fatal(err)
	}
	prefs := preferences.NewService(store, app)
	if _, err := prefs.SaveCoinGeckoAPIKey("synthetic-key"); err != nil {
		t.Fatal(err)
	}
	service := NewService(app, store, nil, nil)

	for _, tc := range []struct {
		action, broken string
		appearance     settings.Appearance
	}{
		{"save", `{"schema_version":2,"appearance":"dark","accent":"invalid"}`, settings.AppearanceDark},
		{"reset", "broken", settings.AppearanceSystem},
	} {
		t.Run(tc.action, func(t *testing.T) {
			if err := os.WriteFile(store.Path, []byte(tc.broken), 0o600); err != nil {
				t.Fatal(err)
			}
			dest := filepath.Join(dir, tc.action+application.BackupFileExt)
			if _, err := service.CreateAt(dest, nil); err == nil {
				t.Fatal("backup accepted recovered preferences")
			}
			if _, err := os.Stat(dest); !os.IsNotExist(err) {
				t.Fatalf("unexpected backup destination: %v", err)
			}
			value, status, err := store.LoadWithStatus()
			if err != nil || status != settings.LoadStatusRecovered || value.Appearance != tc.appearance ||
				value.Accent != settings.Default().Accent || value.CoinGeckoAPIKey != "synthetic-key" {
				t.Fatalf("unexpected recovered settings: status %v, error %v", status, err)
			}
			if raw, err := os.ReadFile(store.Path); err != nil || string(raw) != tc.broken {
				t.Fatalf("automatic read changed the damaged preferences: %v", err)
			}
			if tc.action == "reset" {
				_, err = prefs.Reset()
			} else {
				var draft preferences.SettingsDTO
				draft, err = prefs.Load()
				if err == nil {
					err = prefs.Save(draft)
				}
			}
			if err != nil {
				t.Fatal(err)
			}
			value, status, err = store.LoadWithStatus()
			if err != nil || status != settings.LoadStatusClean || value.CoinGeckoAPIKey != "synthetic-key" {
				t.Fatalf("explicit repair did not restore clean preferences: status %v, error %v", status, err)
			}
			if backup, err := service.CreateAt(dest, nil); err != nil || backup.VerificationResult != "ok" {
				t.Fatalf("backup unavailable after explicit repair: %v", err)
			}
		})
	}
}
