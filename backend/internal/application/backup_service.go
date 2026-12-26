package application

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/version"
)

func (s *Service) CreateBackup(ctx context.Context, destPath string, settingsJSON []byte) (BackupCreateResult, error) {
	return s.CreateBackupReplacing(ctx, destPath, settingsJSON, nil)
}

// CreateBackupReplacing replaces only the regular file the user confirmed.
// Nil requests exclusive creation of a new backup.
func (s *Service) CreateBackupReplacing(ctx context.Context, destPath string, settingsJSON []byte, replace os.FileInfo) (BackupCreateResult, error) {
	runtime, err := s.requireBackup()
	if err != nil {
		return BackupCreateResult{}, err
	}
	live := s.livePath()
	if live == "" {
		return BackupCreateResult{}, &domain.Error{Code: domain.ErrUnavailable, Message: "database is not available"}
	}
	if !strings.HasSuffix(strings.ToLower(destPath), runtime.FileExt()) {
		destPath += runtime.FileExt()
	}
	if replace != nil {
		ledger, err := os.Stat(live)
		if err != nil || !replace.Mode().IsRegular() || os.SameFile(ledger, replace) {
			return BackupCreateResult{}, &domain.Error{Code: domain.ErrValidation, Field: "destination", Message: "choose a different backup file"}
		}
	}
	if len(settingsJSON) == 0 {
		settingsJSON = []byte("{}\n")
	}
	var result BackupCreateResult
	err = s.WithExclusive(ctx, ExclusiveBackup, func(ctx context.Context) error {
		databaseBytes, counts, err := s.backupSnapshot(ctx, runtime)
		if err != nil {
			return err
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		pkg := BackupPackage{
			CreatedAt: s.clock().UTC().Format(time.RFC3339),
			Database:  databaseBytes,
			Settings:  settingsJSON,
			Counts:    counts,
		}
		if writeErr := runtime.WritePackage(destPath, pkg, replace); writeErr != nil {
			return writeErr
		}
		written, readPkgErr := runtime.ReadPackage(destPath)
		if readPkgErr != nil {
			return readPkgErr
		}
		status := BackupStatus{
			BackupFileName: filepath.Base(destPath), CreatedAt: written.CreatedAt, SchemaVersion: written.SchemaVersion,
			AppVersion: written.AppVersion, AppBuild: written.AppBuild, VerificationResult: "ok",
		}
		if statusErr := runtime.WriteStatus(live, status); statusErr != nil {
			return statusErr
		}
		result = BackupCreateResult{
			FileName: status.BackupFileName, CreatedAt: status.CreatedAt, SchemaVersion: status.SchemaVersion,
			AppVersion: version.Version, AppBuild: version.Build, Accounts: counts.Accounts, Holdings: counts.Holdings,
			Activities: counts.Activities, VerificationResult: "ok",
		}
		return nil
	})
	return result, err
}

func (s *Service) backupSnapshot(ctx context.Context, runtime BackupRuntime) (data []byte, counts EntityCounts, err error) {
	// Never stage the raw ledger on the user's chosen (possibly synced)
	// destination. Remove the private copy and any sidecars before publishing.
	dir, err := os.MkdirTemp("", ".nestsaldo-snapshot-*")
	if err != nil {
		return nil, counts, &domain.Error{Code: domain.ErrUnavailable, Message: "backup workspace could not be created"}
	}
	defer func() {
		if cleanupErr := os.RemoveAll(dir); cleanupErr != nil && err == nil {
			err = &domain.Error{Code: domain.ErrUnavailable, Message: "backup workspace could not be removed"}
		}
	}()
	snapshot := filepath.Join(dir, "ledger.sqlite3")
	s.LockWrites()
	err = s.SnapshotTo(ctx, snapshot)
	s.UnlockWrites()
	if err != nil {
		return nil, counts, err
	}
	export, err := runtime.PrepareSnapshot(ctx, snapshot)
	if err != nil {
		return nil, counts, err
	}
	info, err := os.Stat(export)
	if err != nil {
		return nil, counts, &domain.Error{Code: domain.ErrUnavailable, Message: "the database snapshot could not be inspected"}
	}
	if info.Size() > runtime.MaxPackageBytes() {
		return nil, counts, &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup member exceeds the size limit"}
	}
	_, counts, err = runtime.InspectDatabase(ctx, export)
	if err != nil {
		return nil, counts, err
	}
	if err := ctx.Err(); err != nil {
		return nil, counts, err
	}
	data, err = os.ReadFile(export)
	if err != nil {
		return nil, counts, &domain.Error{Code: domain.ErrUnavailable, Message: "the database snapshot could not be read"}
	}
	return data, counts, nil
}

func (s *Service) LastBackupStatus() (BackupStatus, bool, error) {
	runtime, err := s.requireBackup()
	if err != nil {
		return BackupStatus{}, false, err
	}
	live := s.livePath()
	if live == "" {
		return BackupStatus{}, false, nil
	}
	status, err := runtime.ReadStatus(live)
	if err != nil {
		if os.IsNotExist(err) {
			return BackupStatus{}, false, nil
		}
		return BackupStatus{}, false, err
	}
	return status, true, nil
}

func (s *Service) DefaultBackupFileName() string {
	runtime := s.backupRuntime()
	if runtime == nil {
		return version.DisplayName + " Backup" + BackupFileExt
	}
	return runtime.DefaultFileName(s.clock())
}
