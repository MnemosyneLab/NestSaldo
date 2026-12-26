package backup

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
)

type RestoreClasses struct {
	Chrome  bool
	Format  bool
	Routing bool
}

// SessionHooks are optional. When the live database was never opened, all
// hooks are nil and InstallRestore only moves files.
type SessionHooks struct {
	Quiesce    func(context.Context) error
	Checkpoint func(context.Context) error
	Close      func() error
}

func InstallRestore(ctx context.Context, liveDBPath string, pkg Package, hooks *SessionHooks, classes RestoreClasses, now time.Time) error {
	return restoreFiles{syncDir}.installRestore(ctx, liveDBPath, pkg, hooks, classes, now)
}

func (fs restoreFiles) installRestore(ctx context.Context, liveDBPath string, pkg Package, hooks *SessionHooks, classes RestoreClasses, now time.Time) (result error) {
	// The host holds the instance lock and reconciles old journals on
	// startup. A retry must never replace a still-pending journal.
	if _, err := os.Lstat(JournalPath(liveDBPath)); !os.IsNotExist(err) {
		return recoveryBlocked("an unfinished restore must be reconciled first")
	}
	// Reject unsupported live entries before quiescing a working session.
	// The move rechecks the group after SQLite checkpoints and closes it.
	if _, err := movableGroup(liveDBPath); err != nil {
		return err
	}
	dir := filepath.Dir(liveDBPath)
	stagingName, err := uniqueGroupName(liveDBPath, now, "restore-staging")
	if err != nil {
		return err
	}
	stagingPath := filepath.Join(dir, stagingName)
	if err := fs.extractDatabase(pkg, stagingPath); err != nil {
		return err
	}
	journaled := false
	defer func() {
		if !journaled {
			if err := removeStagingGroup(stagingPath); err != nil {
				result = errors.Join(result, err)
			}
		}
	}()
	if err := verifyRestoreCandidate(ctx, stagingPath); err != nil {
		return err
	}
	if hooks != nil && hooks.Quiesce != nil {
		if err := hooks.Quiesce(ctx); err != nil {
			return err
		}
	}
	if hooks != nil && hooks.Checkpoint != nil {
		if err := hooks.Checkpoint(ctx); err != nil {
			return err
		}
	}
	safetyName, err := UniqueSafetyName(liveDBPath, now)
	if err != nil {
		return err
	}
	originalPresent := GroupExists(liveDBPath)
	journal := Journal{
		Operation:       "restore",
		State:           StatePrepared,
		StartedAt:       now.UTC().Format(time.RFC3339),
		LiveName:        filepath.Base(liveDBPath),
		SafetyName:      safetyName,
		StagingName:     stagingName,
		OriginalPresent: &originalPresent,
		BackupSHA256:    pkg.Manifest.Members[MemberDatabase].SHA256,
		AppVersion:      pkg.Manifest.AppVersion,
		AppBuild:        pkg.Manifest.AppBuild,
		SchemaVersion:   pkg.Manifest.SchemaVersion,
		BackupFormat:    pkg.Manifest.FormatVersion,
		RestoreChrome:   classes.Chrome,
		RestoreFormat:   classes.Format,
		RestoreRouting:  classes.Routing,
		SettingsJSON:    string(pkg.Settings),
	}
	if err := fs.writeJournal(liveDBPath, journal); err != nil {
		// The journal rename may have succeeded before the directory
		// sync failed. Its staging group now belongs to startup recovery.
		_, statErr := os.Lstat(JournalPath(liveDBPath))
		journaled = !os.IsNotExist(statErr)
		return err
	}
	journaled = true
	if hooks != nil && hooks.Close != nil {
		if err := hooks.Close(); err != nil {
			if err := RemoveJournal(liveDBPath); err != nil {
				return err
			}
			journaled = false
			return &domain.Error{Code: domain.ErrBackupRestoreSwapFailed, Message: "the current database session could not be closed"}
		}
	}
	if GroupExists(liveDBPath) {
		if err := fs.moveGroup(liveDBPath, filepath.Join(dir, safetyName)); err != nil {
			return err
		}
	}
	journal.State = StateOriginalRenamed
	if err := fs.writeJournal(liveDBPath, journal); err != nil {
		return err
	}
	if err := fs.moveGroup(stagingPath, liveDBPath); err != nil {
		// A sync failure after the rename (or a split group) must stay
		// in StateOriginalRenamed for the existing recovery state machine.
		if originalPresent && !GroupExists(liveDBPath) && fileExists(stagingPath) {
			if rollbackErr := beginSafetyRollback(liveDBPath, journal); rollbackErr != nil {
				return rollbackErr
			}
		}
		return err
	}
	journal.State = StateReplacementInstalled
	if err := fs.writeJournal(liveDBPath, journal); err != nil {
		return err
	}
	return nil
}

func verifyRestoreCandidate(ctx context.Context, path string) error {
	db, err := openVerifiedBackupDatabase(ctx, path)
	if err != nil {
		return err
	}
	return db.Close()
}

// Both backup creation and restore must check retained reports before
// replacing an existing file. Ordinary read-only sessions skip this scan.
func openVerifiedBackupDatabase(ctx context.Context, path string) (*sqlite.DB, error) {
	db, err := sqlite.OpenReadOnlyForVerifyContext(ctx, path)
	if err != nil {
		return nil, err
	}
	if err := db.VerifyWealthReportArchive(ctx); err != nil {
		_ = db.Close()
		if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
			return nil, err
		}
		return nil, &domain.Error{Code: domain.ErrBackupIntegrityFailed, Field: "report", Message: "wealth report archive failed integrity verification"}
	}
	return db, nil
}
