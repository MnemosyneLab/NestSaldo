package backup

import (
	"errors"
	"os"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

// publishBackup reports whether the caller still owns the staging path and
// may remove it. An unconfirmed file is never discarded, even if a second
// program changes the destination during an atomic exchange.
func publishBackup(staged, dest string, approved os.FileInfo) (bool, error) {
	changed := &domain.Error{Code: domain.ErrConflict, Field: "backupDestination", Message: "the backup destination changed; select it again"}
	failed := &domain.Error{Code: domain.ErrUnavailable, Message: "the backup file could not be published"}
	if approved == nil {
		err := moveBackupNoReplace(staged, dest)
		if errors.Is(err, os.ErrExist) {
			return true, changed
		}
		if err != nil {
			return true, failed
		}
		return false, nil
	}
	before, err := os.Lstat(dest)
	if err != nil || !sameBackupTarget(approved, before) {
		return true, changed
	}
	ours, err := os.Lstat(staged)
	if err != nil {
		return true, failed
	}
	if err := exchangeBackup(staged, dest); err != nil {
		return true, failed
	}
	// Inspect the displaced inode after the exchange. A pathname precheck
	// alone would allow a different file to be destroyed between check/rename.
	displaced, err := os.Lstat(staged)
	if err == nil && sameBackupTarget(approved, displaced) {
		return true, nil
	}
	preserved := &domain.Error{Code: domain.ErrConflict, Field: "backupRecoveryFile", Message: "a concurrent file change was preserved in the backup directory"}
	now, err := os.Lstat(dest)
	if err != nil || !os.SameFile(ours, now) {
		return false, preserved
	}
	if err := exchangeBackup(staged, dest); err != nil {
		return false, preserved
	}
	back, err := os.Lstat(staged)
	if err != nil || !os.SameFile(ours, back) {
		return false, preserved
	}
	return true, changed
}

func sameBackupTarget(approved, actual os.FileInfo) bool {
	return approved.Mode().IsRegular() && actual.Mode().IsRegular() && os.SameFile(approved, actual) &&
		approved.Size() == actual.Size() && approved.ModTime().Equal(actual.ModTime())
}
