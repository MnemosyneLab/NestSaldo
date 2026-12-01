package data

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/native"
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
		{"Nestworth Backup 2026-11-30 15-23.nestworthui-backup", "Nestworth Backup 2026-11-30 15-23.nestworthui-backup"},
		{"Synthetic backup", "Synthetic backup.nestworthui-backup"},
		{"Synthetic.NESTWORTHUI-BACKUP", "Synthetic.NESTWORTHUI-BACKUP"},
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
