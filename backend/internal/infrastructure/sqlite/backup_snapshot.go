package sqlite

import (
	"context"
	"path/filepath"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

// PrepareBackupSnapshot operates only on the private VACUUM INTO copy. Probe
// that copy so the decision and export see the same state.
// The caller verifies the resulting file before reading the archive member.
func PrepareBackupSnapshot(ctx context.Context, path string) (string, error) {
	probe, err := openReadOnlyNative(path)
	if err != nil {
		return "", err
	}
	hasConnection, err := snapshotHasConnection(ctx, probe)
	closeErr := probe.Close()
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	if err != nil || closeErr != nil {
		return "", &domain.Error{Code: domain.ErrBackupIntegrityFailed, Message: "backup configuration could not be checked"}
	}
	if !hasConnection {
		return path, nil
	}

	db, err := OpenExisting(path)
	if err != nil {
		return "", &domain.Error{Code: domain.ErrBackupIntegrityFailed, Message: "backup snapshot could not be opened"}
	}
	defer db.Close()
	// Fold only this configuration change. Pending financial changes must
	// still invalidate reports, while fresh reports keep their source token.
	if err := NewConfigurationRepository(db).DeleteConfiguration(settings.MCPConnectionKey); err != nil {
		return "", &domain.Error{Code: domain.ErrBackupIntegrityFailed, Message: "backup authorization could not be removed"}
	}
	if present, err := snapshotHasConnection(ctx, db); err != nil || present {
		return "", &domain.Error{Code: domain.ErrBackupIntegrityFailed, Message: "backup authorization removal could not be verified"}
	}
	// DELETE alone can leave credentials in unused page space or the WAL.
	// Publish only a compact new file built from the remaining logical rows.
	export := filepath.Join(filepath.Dir(path), "export.sqlite3")
	if err := db.SnapshotTo(ctx, export); err != nil {
		return "", err
	}
	return export, nil
}

func snapshotHasConnection(ctx context.Context, db *DB) (bool, error) {
	var found bool
	err := db.SQL.QueryRowContext(ctx,
		"SELECT EXISTS (SELECT 1 FROM app_configuration WHERE key=?)", settings.MCPConnectionKey).Scan(&found)
	return found, err
}
