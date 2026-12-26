package backup

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
)

// The stale WAL is compatible with the archived main file. Integrity checks
// alone cannot tell that it came from a different, later copy.
func TestRestoreIsolatesStaleStagingGroup(t *testing.T) {
	source := filepath.Join(t.TempDir(), "source.db")
	writeRecoveryFile(t, source, recoveryDatabase(t, "Synthetic A"))
	db, err := sqlite.OpenExisting(source)
	if err != nil {
		t.Fatal(err)
	}
	app := application.NewService(sqlite.NewRepository(db))
	app.SetLiveDatabasePath(source)
	app.SetBackup(NewRuntime())
	archive := filepath.Join(t.TempDir(), "synthetic"+FileExt)
	if _, err := app.CreateBackup(t.Context(), archive, nil); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	before := restoreFileBytes(t, archive)
	pkg, err := ReadPackage(archive)
	if err != nil {
		t.Fatal(err)
	}

	other := filepath.Join(t.TempDir(), "copy.db")
	writeRecoveryFile(t, other, pkg.Database)
	copyDB, err := sqlite.OpenExisting(other)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = copyDB.Close() })
	if err := copyDB.CheckpointWAL(t.Context()); err != nil {
		t.Fatal(err)
	}
	if _, err := copyDB.SQL.Exec("UPDATE households SET name='Synthetic B'"); err != nil {
		t.Fatal(err)
	}
	stale := map[string][]byte{"": pkg.Database, "-wal": restoreFileBytes(t, other+"-wal"), "-shm": restoreFileBytes(t, other+"-shm")}
	if err := copyDB.Close(); err != nil {
		t.Fatal(err)
	}
	control := filepath.Join(t.TempDir(), "control.db")
	for suffix, data := range stale {
		writeRecoveryFile(t, control+suffix, data)
	}
	assertRecoveryHousehold(t, control, "Synthetic B")

	original := recoveryDatabase(t, "Synthetic original")
	for _, tc := range []struct {
		name     string
		suffixes []string
		existing bool
	}{
		{"clean", nil, false},
		{"wal", []string{"-wal"}, false},
		{"shm", []string{"-shm"}, false},
		{"wal-and-shm", []string{"-wal", "-shm"}, false},
		{"existing-live", []string{"", "-wal", "-shm"}, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			live := filepath.Join(dir, "ledger.db")
			unlock, err := AcquireInstanceLock(live)
			if err != nil {
				t.Fatal(err)
			}
			defer unlock()
			if tc.existing {
				writeRecoveryFile(t, live, original)
			}
			legacy := filepath.Join(dir, StagingName(live))
			for _, suffix := range tc.suffixes {
				writeRecoveryFile(t, legacy+suffix, stale[suffix])
			}
			recovery := application.NewRecovery(live, NewRuntime(), nil)
			defer recovery.Shutdown()
			preview, err := recovery.InspectBackup(t.Context(), archive)
			if err != nil || preview.BackupHousehold != "Synthetic A" {
				t.Fatalf("wrong preview %q: %v", preview.BackupHousehold, err)
			}
			_, err = recovery.ConfirmRestore(t.Context(), application.RestoreConfirmInput{Token: preview.Token, Confirmation: "RESTORE", Acknowledged: true})
			if err != nil {
				t.Fatal(err)
			}
			journal, err := ReadJournal(live)
			if err != nil {
				t.Fatal(err)
			}
			if err := ReconcileOnStartup(live, nil); err != nil {
				t.Fatal(err)
			}
			assertRecoveryHousehold(t, live, "Synthetic A")
			assertRecoveryFinished(t, live, journal)
			assertRecoveryBytes(t, archive, before)
			if tc.existing {
				assertRecoveryBytes(t, filepath.Join(dir, journal.SafetyName), original)
			}
			for _, suffix := range tc.suffixes {
				assertRecoveryBytes(t, legacy+suffix, stale[suffix])
			}
		})
	}
}

func TestInstallRestoreRespectsPendingJournal(t *testing.T) {
	live := filepath.Join(t.TempDir(), "synthetic.db")
	pending := recoveryJournal(live, StateOriginalRenamed)
	candidate := filepath.Join(filepath.Dir(live), pending.StagingName)
	group := recoveryWALDatabase(t, "Pending")
	for suffix, data := range group {
		writeRecoveryFile(t, candidate+suffix, data)
	}
	writeRecoveryJournal(t, live, pending, "absent")
	before := restoreFileBytes(t, JournalPath(live))
	pkg := syntheticRestorePackage(t, "Later")
	if err := InstallRestore(t.Context(), live, pkg, nil, RestoreClasses{}, time.Now()); err == nil {
		t.Fatal("restore overwrote a pending journal")
	}
	assertRecoveryBytes(t, JournalPath(live), before)
	for suffix, data := range group {
		assertRecoveryBytes(t, candidate+suffix, data)
	}
	if err := ReconcileOnStartup(live, nil); err != nil {
		t.Fatal(err)
	}
	assertRecoveryHousehold(t, live, "Pending")
	assertRecoveryFinished(t, live, pending)
}

func syntheticRestorePackage(t *testing.T, household string) Package {
	t.Helper()
	data := recoveryDatabase(t, household)
	config := []byte("{}")
	return Package{Manifest: NewManifest(time.Now(), data, config, sqlite.EntityCounts{}), Database: data, Settings: config}
}

func TestInstallRestoreDirectorySyncFailure(t *testing.T) {
	original := recoveryDatabase(t, "Original")
	pkg := syntheticRestorePackage(t, "Replacement")
	// Fail one directory flush at a time, after the corresponding rename.
	// Do not assume the error rolled back any of the preceding filesystem work.
	for _, tc := range []struct {
		name     string
		existing bool
		failAt   int
		state    string
		want     string
	}{
		{"extract", true, 1, "", "Original"},
		{"prepared", true, 2, StatePrepared, "Original"},
		{"safety-moved", true, 3, StatePrepared, "Original"},
		{"original-renamed", true, 4, StateOriginalRenamed, "Original"},
		{"staging-moved", true, 5, StateOriginalRenamed, "Replacement"},
		{"installed", true, 6, StateReplacementInstalled, "Replacement"},
		{"first-prepared", false, 2, StatePrepared, "Replacement"},
		{"first-original-renamed", false, 3, StateOriginalRenamed, "Replacement"},
		{"first-staging-moved", false, 4, StateOriginalRenamed, "Replacement"},
		{"first-installed", false, 5, StateReplacementInstalled, "Replacement"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			live := filepath.Join(dir, "ledger.db")
			if tc.existing {
				writeRecoveryFile(t, live, original)
			}
			calls := 0
			fs := restoreFiles{syncDir: func(path string) error {
				calls++
				if calls == tc.failAt {
					return errors.New("injected directory sync failure")
				}
				return syncDir(path)
			}}
			err := fs.installRestore(t.Context(), live, pkg, nil, RestoreClasses{}, time.Now())
			if err == nil || calls != tc.failAt {
				t.Fatalf("install returned %v after %d flushes, expected to stop on %d", err, calls, tc.failAt)
			}
			if tc.state == "" {
				assertOnlyOriginal(t, live, original)
				return
			}
			journal, err := ReadJournal(live)
			if err != nil || journal.State != tc.state {
				t.Fatalf("journal = %q, want %q: %v", journal.State, tc.state, err)
			}
			if err := ReconcileOnStartup(live, nil); err != nil {
				t.Fatal(err)
			}
			if tc.existing {
				path := live
				if tc.want == "Replacement" {
					path = filepath.Join(dir, journal.SafetyName)
				}
				assertRecoveryBytes(t, path, original)
			}
			assertRecoveryHousehold(t, live, tc.want)
			assertRecoveryFinished(t, live, journal)
		})
	}
}

func TestExtractDatabaseRejectsOccupiedGroup(t *testing.T) {
	pkg := syntheticRestorePackage(t, "Replacement")
	for _, suffix := range []string{"", "-wal", "-shm", "-journal"} {
		t.Run("existing"+suffix, func(t *testing.T) {
			dest := filepath.Join(t.TempDir(), "candidate.db")
			other := []byte("unrelated file")
			writeRecoveryFile(t, dest+suffix, other)
			if err := ExtractDatabase(pkg, dest); err == nil {
				t.Fatal("occupied database group accepted")
			}
			assertOnlyOriginal(t, dest+suffix, other)
		})
	}
}

func TestRestoreDiscardsOnlyUnjournaledStaging(t *testing.T) {
	original := recoveryDatabase(t, "Original")
	pkg := syntheticRestorePackage(t, "Replacement")
	for _, phase := range []string{"verification", "quiesce", "checkpoint", "close"} {
		t.Run(phase, func(t *testing.T) {
			live := filepath.Join(t.TempDir(), "ledger.db")
			writeRecoveryFile(t, live, original)
			candidate := pkg
			hooks := &SessionHooks{}
			fail := errors.New("injected failure")
			switch phase {
			case "verification":
				// Keep the valid native header but break the verified schema.
				path := filepath.Join(t.TempDir(), "damaged.db")
				writeRecoveryFile(t, path, pkg.Database)
				db, err := sqlite.OpenExisting(path)
				if err != nil {
					t.Fatal(err)
				}
				if _, err := db.SQL.Exec("DROP TRIGGER financial_source_households_insert"); err != nil {
					t.Fatal(err)
				}
				if err := db.Close(); err != nil {
					t.Fatal(err)
				}
				damaged := restoreFileBytes(t, path)
				candidate.Database = damaged
				candidate.Manifest = NewManifest(time.Now(), damaged, pkg.Settings, sqlite.EntityCounts{})
			case "quiesce":
				hooks.Quiesce = func(context.Context) error { return fail }
			case "checkpoint":
				hooks.Checkpoint = func(context.Context) error { return fail }
			case "close":
				hooks.Close = func() error { return fail }
			}
			if err := InstallRestore(t.Context(), live, candidate, hooks, RestoreClasses{}, time.Now()); err == nil {
				t.Fatalf("%s failure did not stop restore", phase)
			}
			assertOnlyOriginal(t, live, original)
		})
	}
}

func assertOnlyOriginal(t *testing.T, path string, data []byte) {
	t.Helper()
	assertRecoveryBytes(t, path, data)
	files, err := os.ReadDir(filepath.Dir(path))
	if err != nil || len(files) != 1 {
		t.Fatalf("unexpected artifacts after failed restore: %v, %v", files, err)
	}
}

func TestRestoreRejectsConflictingStagingCleanup(t *testing.T) {
	for _, conflict := range []string{"live", "safety", "directory"} {
		t.Run(conflict, func(t *testing.T) {
			dir := t.TempDir()
			live := filepath.Join(dir, "ledger.db")
			original := []byte("original")
			writeRecoveryFile(t, live, original)
			journal := recoveryJournal(live, StatePrepared)
			switch conflict {
			case "live":
				journal.StagingName = journal.LiveName
			case "safety":
				journal.SafetyName = journal.StagingName
			case "directory":
				if err := os.Mkdir(filepath.Join(dir, journal.StagingName)+"-wal", 0o700); err != nil {
					t.Fatal(err)
				}
			}
			writeRecoveryJournal(t, live, journal, "present")
			before := restoreFileBytes(t, JournalPath(live))
			if err := ReconcileOnStartup(live, nil); err == nil {
				t.Fatal("conflicting staging cleanup succeeded")
			}
			assertRecoveryBytes(t, live, original)
			assertRecoveryBytes(t, JournalPath(live), before)
		})
	}
}

// A leftover entry that cannot travel with the main database would occupy
// the destination of both the replacement and a safety rollback.
func TestInstallRestoreRejectsUnmovableLiveGroup(t *testing.T) {
	original := recoveryDatabase(t, "Original")
	pkg := syntheticRestorePackage(t, "Replacement")
	for _, tc := range []struct{ suffix, kind string }{
		{"-journal", "file"},
		{"-wal", "directory"},
		{"-shm", "directory"},
		{"-wal", "broken-link"},
		{"-shm", "broken-link"},
	} {
		t.Run(tc.suffix+"/"+tc.kind, func(t *testing.T) {
			dir := t.TempDir()
			live := filepath.Join(dir, "ledger.db")
			writeRecoveryFile(t, live, original)
			path := live + tc.suffix
			switch tc.kind {
			case "file":
				writeRecoveryFile(t, path, []byte("pending rollback"))
			case "directory":
				if err := os.Mkdir(path, 0o700); err != nil {
					t.Fatal(err)
				}
			case "broken-link":
				if err := os.Symlink("missing", path); err != nil {
					t.Fatal(err)
				}
			}
			before, err := os.Lstat(path)
			if err != nil {
				t.Fatal(err)
			}
			called := false
			hooks := &SessionHooks{Quiesce: func(context.Context) error { called = true; return nil }}
			err = InstallRestore(t.Context(), live, pkg, hooks, RestoreClasses{}, time.Now())
			if err == nil || called {
				t.Fatalf("unmovable live group reached quiesce=%v, err=%v", called, err)
			}
			if err := MoveFileGroup(live, live+".safety"); err == nil {
				t.Fatal("move did not recheck source before rename")
			}
			assertRecoveryBytes(t, live, original)
			after, err := os.Lstat(path)
			if err != nil || !os.SameFile(before, after) {
				t.Fatalf("conflicting file changed: %v", err)
			}
			entries, err := os.ReadDir(dir)
			if err != nil || len(entries) != 2 {
				t.Fatalf("unexpected restore artifacts: %v, %v", entries, err)
			}
		})
	}
}
