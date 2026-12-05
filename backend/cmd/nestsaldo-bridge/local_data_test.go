package main

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/mcpserver"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func TestFirstRunLocalRestore(t *testing.T) {
	const household = "Synthetic archived household"
	archive := firstRunRestoreArchive(t, household, false)
	t.Run("preview cancel and install", func(t *testing.T) {
		initialArchive := readFirstRunRestoreFile(t, archive)
		s, database, preferences := openFirstRunRestoreTarget(t)
		m := s.management
		preview, err := m.inspectLocalBackup(t.Context(), archive)
		if err != nil || preview.Token == "" || preview.BackupHousehold != household || preview.BackupCurrency != "SGD" || preview.HasOpenSession {
			t.Fatalf("unexpected first-run preview: %+v, %v", preview, err)
		}
		m.recovery.DiscardPreview(preview.Token)
		assertNoFirstRunStaging(t, database)
		if _, err := os.Lstat(database); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("preview or cancellation changed the live database path: %v", err)
		}
		input := application.RestoreConfirmInput{Token: preview.Token, Confirmation: "RESTORE", Acknowledged: true}
		_, err = m.confirmLocalBackup(t.Context(), input)
		if problem, ok := errors.AsType[*domain.Error](err); !ok || problem.Code != domain.ErrNotFound {
			t.Fatalf("cancelled preview should be expired: %v", err)
		}

		preview, err = m.inspectLocalBackup(t.Context(), archive)
		if err != nil {
			t.Fatal(err)
		}
		input.Token = preview.Token
		result, err := m.confirmLocalBackup(t.Context(), input)
		if err != nil || !result.RestartRequired || result.ErrorCode != "" || !m.restartRequired {
			t.Fatalf("first-run restore did not require reopening: %+v, %v", result, err)
		}
		assertNoFirstRunStaging(t, database)
		if err := s.close(); err != nil {
			t.Fatal(err)
		}

		reopened, info, err := openStartup(database, preferences, "UTC")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = reopened.close() })
		if info.State != "ready" {
			t.Fatalf("restored ledger did not reach ready: %+v", info)
		}
		if _, err := backup.ReadJournal(database); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("restore journal was not cleared on reopening: %v", err)
		}
		boot, err := reopened.management.app.Bootstrap(t.Context())
		if err != nil || boot.Household == nil || boot.Household.Name != household || boot.Household.BaseCurrency != "SGD" ||
			len(boot.Members) != 1 || boot.Members[0].Name != "Synthetic member" {
			t.Fatalf("restored household does not match the archive: %+v, %v", boot, err)
		}
		origin, err := reopened.management.app.HistoryOrigin(t.Context())
		wantStart := time.Date(2024, time.February, 28, 16, 0, 0, 0, time.UTC)
		if err != nil || origin == nil || origin.Timezone != "Asia/Singapore" || !origin.StartedAt.Equal(wantStart) {
			t.Fatalf("restored history does not match the archive: %+v, %v", origin, err)
		}
		config := sqlite.NewConfigurationRepository(reopened.db)
		if _, found, err := config.LoadConfiguration(settings.MCPConnectionKey); err != nil || found {
			t.Fatalf("restored ledger retained the archived MCP grant: found=%v, err=%v", found, err)
		}
		if state := reopened.management.mcp.Status(); state.Running || state.Endpoint != "" {
			t.Fatal("restored ledger resumed an MCP listener")
		}
		if !bytes.Equal(initialArchive, readFirstRunRestoreFile(t, archive)) {
			t.Fatal("restore modified the source archive")
		}
	})

	t.Run("empty archive", func(t *testing.T) {
		archive := firstRunRestoreArchive(t, "", false)
		s, database, _ := openFirstRunRestoreTarget(t)
		preview, err := s.management.inspectLocalBackup(t.Context(), archive)
		if problem, ok := errors.AsType[*domain.Error](err); !ok || problem.Code != domain.ErrBackupIntegrityFailed || preview.Token != "" {
			t.Fatalf("archive without a household returned a preview: %+v, %v", preview, err)
		}
		assertNoFirstRunStaging(t, database)
	})

	t.Run("cancel WAL archive leaves no extraction sidecars", func(t *testing.T) {
		archive := firstRunRestoreArchive(t, household, true)
		s, database, _ := openFirstRunRestoreTarget(t)
		preview, err := s.management.inspectLocalBackup(t.Context(), archive)
		if err != nil {
			t.Fatal(err)
		}
		s.management.recovery.DiscardPreview(preview.Token)
		assertNoFirstRunStaging(t, database)
	})

	t.Run("target appeared after preview", func(t *testing.T) {
		s, database, _ := openFirstRunRestoreTarget(t)
		m := s.management
		preview, err := m.inspectLocalBackup(t.Context(), archive)
		if err != nil {
			t.Fatal(err)
		}
		// Simulate a file arriving from outside the native session after preview.
		db := seedFirstRunRestoreDatabase(t, database, "Synthetic current household", false)
		if err := db.Close(); err != nil {
			t.Fatal(err)
		}
		before := readFirstRunRestoreFile(t, database)
		result, err := m.confirmLocalBackup(t.Context(), application.RestoreConfirmInput{
			Token: preview.Token, Confirmation: "RESTORE", Acknowledged: true,
		})
		if err == nil || result.RestartRequired || m.restartRequired {
			t.Fatalf("confirmation did not refuse the populated target: %+v, %v", result, err)
		}
		assertNoFirstRunStaging(t, database)
		if !bytes.Equal(before, readFirstRunRestoreFile(t, database)) {
			t.Fatal("confirmation changed the populated target")
		}
	})
}

func openFirstRunRestoreTarget(t *testing.T) (*session, string, string) {
	t.Helper()
	directory := t.TempDir()
	database := filepath.Join(directory, "ledger.sqlite3")
	preferences := filepath.Join(directory, "settings.json")
	s, info, err := openStartup(database, preferences, "UTC")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if s.management != nil {
			_ = s.close()
		}
	})
	if info.State != "empty" || s.management.app != nil {
		t.Fatalf("unexpected state for an absent database: %+v", info)
	}
	return s, database, preferences
}

func firstRunRestoreArchive(t *testing.T, household string, walHeader bool) string {
	t.Helper()
	directory := t.TempDir()
	database := filepath.Join(directory, "archive.sqlite3")
	db := seedFirstRunRestoreDatabase(t, database, household, household != "")
	counts, err := db.EntityCounts(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if walHeader {
		if err := db.CheckpointWAL(t.Context()); err != nil {
			t.Fatal(err)
		}
	} else {
		database = filepath.Join(directory, "snapshot.sqlite3")
		if err := db.SnapshotTo(t.Context(), database); err != nil {
			t.Fatal(err)
		}
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	data := readFirstRunRestoreFile(t, database)
	if walHeader && (len(data) < 20 || data[18] != 2 || data[19] != 2) {
		t.Fatal("the archive fixture must contain a WAL-mode database header")
	}
	preferences, err := settings.PresentationJSON(settings.Default())
	if err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(directory, "synthetic"+backup.FileExt)
	manifest := backup.NewManifest(time.Now(), data, preferences, counts)
	if err := backup.WritePackage(archive, backup.Package{Manifest: manifest, Database: data, Settings: preferences}); err != nil {
		t.Fatal(err)
	}
	return archive
}

func seedFirstRunRestoreDatabase(t *testing.T, path, household string, hasGrant bool) *sqlite.DB {
	t.Helper()
	db, err := sqlite.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if household != "" {
		app := application.NewService(sqlite.NewRepository(db))
		if err := app.CompleteOnboarding(t.Context(), application.OnboardingInput{
			HouseholdName: household, MemberNames: []string{"Synthetic member"}, BaseCurrency: "SGD",
			Timezone: "Asia/Singapore", HistoryStartDate: "2024-02-29",
		}); err != nil {
			t.Fatal(err)
		}
	}
	if hasGrant {
		grant := mcpserver.Config{Enabled: true, Mode: mcpserver.ReadWrite, Port: 39107,
			Token: strings.Repeat("a", 64), InstanceID: "00000000-0000-4000-8000-000000000001"}
		raw, err := jsoncodec.Marshal(grant)
		if err != nil {
			t.Fatal(err)
		}
		if err := sqlite.NewConfigurationRepository(db).SaveConfiguration(settings.MCPConnectionKey, raw); err != nil {
			t.Fatal(err)
		}
	}
	return db
}

func assertNoFirstRunStaging(t *testing.T, database string) {
	t.Helper()
	for _, pattern := range []string{".nestsaldo-inspect-*", ".nestsaldo-restore-*" + backup.FileExt, backup.StagingName(database) + "*"} {
		files, err := filepath.Glob(filepath.Join(filepath.Dir(database), pattern))
		if err != nil || len(files) != 0 {
			t.Fatalf("unexpected restore staging files: %v, %v", files, err)
		}
	}
}

func readFirstRunRestoreFile(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return data
}
