package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

// NewOnboardingRepository rechecks the empty-ledger policy in the same
// transaction that initializes it. Other adapters can still attach their
// own configuration or synthetic markers before completing onboarding.
func NewOnboardingRepository(db *DB) *Repository {
	return &Repository{database: db, requireEmpty: true}
}

// UpgradeLedgerForStartup upgrades a supported legacy ledger before the
// read-only onboarding probe. The caller must hold the ledger's instance lock.
func UpgradeLedgerForStartup(ctx context.Context, path string) error {
	identity, version, err := readDatabaseHeader(path)
	if err != nil || !isUpgradeableSchema(identity, version) {
		return err
	}
	db, err := openDatabaseWithMigrationCheck(path, "sqlite", true, checkStartupMigration)
	if err != nil {
		return err
	}
	return errors.Join(db.CheckpointWAL(ctx), db.Close())
}

func checkStartupMigration(ctx context.Context, tx *sql.Tx) error {
	household, err := readHousehold(ctx, tx)
	if err != nil || household != nil {
		return err
	}
	return verifyEmptyLedgerRows(ctx, tx)
}

// NeedsOnboarding verifies that a native database without a household is safe
// to initialize. A populated database still needs verification at managed open.
func NeedsOnboarding(ctx context.Context, path string) (bool, error) {
	db, err := openReadOnlyNative(path)
	if err != nil {
		return false, err
	}
	defer db.Close()
	tx, err := db.SQL.BeginTx(ctx, nil)
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	household, err := readHousehold(ctx, tx)
	if err != nil || household != nil {
		// The management open verifies a populated ledger before using it.
		return false, err
	}
	if err := verifySchema(ctx, tx); err != nil {
		return false, err
	}
	if err := verifyEmptyLedgerRows(ctx, tx); err != nil {
		return false, err
	}
	return true, nil
}

func verifyEmptyLedgerRows(ctx context.Context, tx *sql.Tx) error {
	empty, err := emptyLedgerRows(ctx, tx)
	if err != nil {
		return err
	}
	if !empty {
		return &domain.Error{Code: domain.ErrDatabaseIntegrityFailed, Message: "ledger without a household contains stored data"}
	}
	return nil
}

func emptyLedgerRows(ctx context.Context, tx *sql.Tx) (bool, error) {
	rows, err := tx.QueryContext(ctx, `SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT GLOB 'sqlite_*'`)
	if err != nil {
		return false, err
	}
	defer rows.Close()
	var tables []string
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			return false, err
		}
		tables = append(tables, name)
	}
	if err := rows.Err(); err != nil {
		return false, err
	}
	for _, name := range tables {
		var hasRows bool
		identifier := "\"" + strings.ReplaceAll(name, "\"", "\"\"") + "\""
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM `+identifier+`)`).Scan(&hasRows); err != nil || hasRows {
			return false, err
		}
	}
	return true, nil
}
