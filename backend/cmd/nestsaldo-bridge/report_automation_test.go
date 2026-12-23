package main

import (
	"path/filepath"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func TestWealthReportWorkerReopenSwitchAndRestore(t *testing.T) {
	dir := t.TempDir()
	database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
	seed := func(path string, enabled bool) {
		t.Helper()
		db := seedFirstRunRestoreDatabase(t, path, "Synthetic reports", false)
		if enabled {
			store := settings.NewStore(preferences)
			if err := store.Attach(sqlite.NewConfigurationRepository(db)); err != nil {
				t.Fatal(err)
			}
			value, err := store.Load()
			if err != nil {
				t.Fatal(err)
			}
			value.AutoGenerateReports = true
			if err := store.Save(value); err != nil {
				t.Fatal(err)
			}
		}
		if err := db.Close(); err != nil {
			t.Fatal(err)
		}
	}
	open := func(path string, enabled bool) *session {
		t.Helper()
		s, info, err := openStartup(path, preferences, "UTC")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = s.close() })
		if info.State != "ready" || (s.management.cancelReports != nil) != enabled {
			t.Fatal("wrong automation policy on open")
		}
		return s
	}
	count := func(s *session) int {
		t.Helper()
		var n int
		if err := s.db.SQL.QueryRow("SELECT COUNT(*) FROM app_configuration WHERE key GLOB 'wealth.report.v1.index.*'").Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	waitForPublication := func(s *session) {
		t.Helper()
		deadline := time.Now().Add(10 * time.Second)
		for s.management.reportRevision.Load() == 0 && time.Now().Before(deadline) {
			time.Sleep(20 * time.Millisecond)
		}
		if s.management.reportRevision.Load() == 0 || count(s) == 0 {
			t.Fatal("automatic report did not publish on startup")
		}
		if s.management.revision.Load() != 0 {
			t.Fatal("automatic publication invalidated unrelated ledger pages")
		}
	}
	archive := firstRunRestoreArchive(t, "Synthetic replacement", false)
	other := filepath.Join(dir, "other.sqlite")
	seed(database, true)
	seed(other, false)
	first := open(database, true)
	waitForPublication(first)
	old := first.management
	if err := first.close(); err != nil || old.cancelReports != nil {
		t.Fatal("close did not drain worker", err)
	}
	switched := open(other, false)
	if count(switched) != 0 {
		t.Fatal("automation followed the shared preference path")
	}
	if err := switched.close(); err != nil {
		t.Fatal(err)
	}
	resumed := open(database, true)
	waitForPublication(resumed)
	m := resumed.management
	preview, err := m.inspectLocalBackup(t.Context(), archive)
	if err != nil {
		t.Fatal(err)
	}
	result, err := m.confirmLocalBackup(t.Context(), application.RestoreConfirmInput{Token: preview.Token, Confirmation: "RESTORE", Acknowledged: true})
	if err != nil || !result.RestartRequired || result.ErrorCode != "" || m.cancelReports != nil {
		t.Fatal("restore did not retire worker", err, result)
	}
	if err := resumed.close(); err != nil {
		t.Fatal(err)
	}
	replacement := open(database, false)
	if count(replacement) != 0 {
		t.Fatal("old session wrote into same-path replacement")
	}
	h, err := replacement.management.app.Household(t.Context())
	if err != nil || h.Name != "Synthetic replacement" {
		t.Fatal("unexpected restored household", err)
	}
}

func TestStartReportsStopsExistingWorker(t *testing.T) {
	dir := t.TempDir()
	database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
	db := seedFirstRunRestoreDatabase(t, database, "Synthetic restart", false)
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	s, _, err := openStartup(database, preferences, "UTC")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.close() })
	prefs := settings.Default()
	prefs.AutoGenerateReports = true
	s.management.startReports(prefs)
	if s.management.cancelReports == nil {
		t.Fatal("expected worker to start")
	}
	// Starting again must stop the prior worker cleanly rather than leaking it.
	s.management.startReports(prefs)
	if s.management.cancelReports == nil {
		t.Fatal("expected replacement worker to run")
	}
	// Disabling via startReports must also stop the existing worker.
	prefs.AutoGenerateReports = false
	s.management.startReports(prefs)
	if s.management.cancelReports != nil {
		t.Fatal("expected startReports with disabled prefs to stop prior worker")
	}
}
