// Package sqlite owns the local business database. UI and application code use
// the repository facade instead of opening SQLite directly.
package sqlite

import (
	"context"
	"database/sql"
	"embed"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	_ "modernc.org/sqlite"
)

//go:embed schema.sql product_access_schema.sql product_access_triggers.sql reconciliation_schema.sql review_schema.sql source_changes_schema.sql review_temporal_schema.sql agent_closures_schema.sql
var schemaFS embed.FS

const CurrentSchemaVersion = 2
const previousSchemaVersion = 1

// SQLite application_id identifies files created by the native app.
const applicationID = 0x4e575549 // NWUI

type BootstrapStatus string

const (
	StatusReady                BootstrapStatus = "ready"
	StatusIncompatibleDatabase BootstrapStatus = "incompatible_database"
	StatusUnsupportedFuture    BootstrapStatus = "unsupported_future_database"
	StatusIntegrityFailed      BootstrapStatus = "integrity_failed"
	StatusUnavailable          BootstrapStatus = "unavailable"
)

type BootstrapError struct {
	Status    BootstrapStatus
	Found     int
	Supported int
	Path      string
	Err       error
}

func (e *BootstrapError) Error() string {
	if e == nil {
		return ""
	}
	path := e.Path
	if path == "" {
		path = "(unknown path)"
	}
	if e.Status == StatusUnsupportedFuture || e.Status == StatusIncompatibleDatabase {
		return fmt.Sprintf("incompatible database: found version %d, supported version %d, path %s; preserve the original and create a new database", e.Found, e.Supported, path)
	}
	if e.Err == nil {
		return fmt.Sprintf("%s: found version %d, supported version %d, path %s; please create a new database", e.Status, e.Found, e.Supported, path)
	}
	return fmt.Sprintf("%s: found version %d, supported version %d, path %s: %v; please create a new database", e.Status, e.Found, e.Supported, path, e.Err)
}

func (e *BootstrapError) Unwrap() error { return e.Err }

// SafeError maps a bootstrap failure to a user-facing domain error without
// filesystem paths, SQL, or driver text.
func (e *BootstrapError) SafeError() *domain.Error {
	if e == nil {
		return &domain.Error{Code: domain.ErrDatabaseUnavailable, Field: "database", Message: "the local database could not be opened"}
	}
	switch e.Status {
	case StatusIncompatibleDatabase:
		return &domain.Error{Code: domain.ErrDatabaseIncompatible, Field: "database", Message: "this database was not created by this NestSaldo version"}
	case StatusUnsupportedFuture:
		return &domain.Error{Code: domain.ErrDatabaseFromNewerVersion, Field: "database", Message: "this database was created by a newer NestSaldo version"}
	case StatusIntegrityFailed:
		return &domain.Error{Code: domain.ErrDatabaseIntegrityFailed, Field: "database", Message: "the local database failed an integrity check"}
	default:
		return &domain.Error{Code: domain.ErrDatabaseUnavailable, Field: "database", Message: "the local database could not be opened"}
	}
}

// DB is a single local SQLite connection pool. It is intentionally capped at
// one writer connection to make transaction boundaries and snapshots explicit.
type DB struct {
	SQL                  *sql.DB
	Path                 string
	Status               BootstrapStatus
	reviewClock          reviewTemporalClock
	reviewCertificateKey reviewCertificateKey
	reviewPrefixMemo     reviewPrefixMemoState
	readVersionIdentity  readVersionConnectionIdentity
	// Process-private genesis evidence. Existing files never get it;
	// publication/handling/import consumes it before exposing review history.
	reviewInitialPublicationAllowed atomic.Bool
	reviewGenesisConnection         any
	reviewGenesisDataVersion        int64
	// Any DDL after verified open conservatively disables no-change reuse for
	// this handle, including drop/recreate of a tracking trigger around DML.
	reviewVerifiedSchemaVersion int
}

func Open(path string) (*DB, error) { return openDatabase(path, "sqlite", false) }

// OpenExisting verifies and opens a native database without creating the file.
func OpenExisting(path string) (*DB, error) { return openDatabase(path, "sqlite", true) }

func openDatabase(path, driverName string, requireExisting bool) (*DB, error) {
	return openDatabaseWithMigrationCheck(path, driverName, requireExisting, nil)
}

func openDatabaseWithMigrationCheck(path, driverName string, requireExisting bool, beforeMigration func(context.Context, *sql.Tx) error) (*DB, error) {
	if strings.TrimSpace(path) == "" {
		return nil, &BootstrapError{Status: StatusUnavailable, Err: errors.New("database path is empty")}
	}
	if path != ":memory:" && !requireExisting {
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			return nil, &BootstrapError{Status: StatusUnavailable, Err: err}
		}
	}
	existed, err := databaseExists(path)
	if err != nil {
		return nil, &BootstrapError{Status: StatusUnavailable, Supported: CurrentSchemaVersion, Err: err}
	}
	if requireExisting && !existed {
		return nil, &BootstrapError{Status: StatusUnavailable, Supported: CurrentSchemaVersion, Path: path, Err: os.ErrNotExist}
	}
	// Check the file header without opening SQLite so rejected files cannot
	// acquire WAL/SHM sidecars or run recovery.
	pragmas := url.Values{
		"_txlock": {"immediate"},
		"_pragma": {"busy_timeout=5000", "foreign_keys=1", "recursive_triggers=1"},
	}
	if existed {
		identity, found, err := readDatabaseHeader(path)
		if err != nil {
			return nil, &BootstrapError{Status: StatusIntegrityFailed, Supported: CurrentSchemaVersion, Path: path, Err: err}
		}
		if status := unsupportedSchema(identity, found); !isUpgradeableSchema(identity, found) && status != "" {
			return nil, &BootstrapError{Status: status, Found: found, Supported: CurrentSchemaVersion, Path: path}
		}
		pragmas.Set("mode", "rw")
	}
	dsn, err := sqliteDSN(path, pragmas)
	if err != nil {
		return nil, &BootstrapError{Status: StatusUnavailable, Supported: CurrentSchemaVersion, Path: path, Err: err}
	}
	database, err := sql.Open(driverName, dsn)
	if err != nil {
		return nil, &BootstrapError{Status: StatusUnavailable, Err: err}
	}
	database.SetMaxOpenConns(1)
	database.SetMaxIdleConns(1)
	database.SetConnMaxLifetime(0)
	closeOnError := func(status BootstrapStatus, found int, cause error) (*DB, error) {
		_ = database.Close()
		return nil, &BootstrapError{Status: status, Found: found, Supported: CurrentSchemaVersion, Path: path, Err: cause}
	}
	identity, found, err := readSchemaIdentity(context.Background(), database)
	if err != nil {
		return closeOnError(StatusUnavailable, 0, err)
	}
	initializedHere := !existed && identity == 0 && found == 0
	if status := unsupportedSchema(identity, found); !initializedHere && !isUpgradeableSchema(identity, found) && status != "" {
		return closeOnError(status, found, nil)
	}
	if initializedHere {
		tx, err := database.BeginTx(context.Background(), nil)
		if err != nil {
			return closeOnError(StatusUnavailable, found, err)
		}
		if err := createCurrentSchema(context.Background(), tx); err != nil {
			_ = tx.Rollback()
			return closeOnError(StatusUnavailable, found, err)
		}
		if err := verifySchema(context.Background(), tx); err != nil {
			_ = tx.Rollback()
			return closeOnError(StatusIntegrityFailed, CurrentSchemaVersion, err)
		}
		if err := tx.Commit(); err != nil {
			return closeOnError(StatusUnavailable, CurrentSchemaVersion, err)
		}
	} else if isUpgradeableSchema(identity, found) {
		if err := migrateNativeSchema(context.Background(), database, beforeMigration); err != nil {
			return closeOnError(StatusIntegrityFailed, found, err)
		}
	} else {
		if err := verifySchema(context.Background(), database); err != nil {
			return closeOnError(StatusIntegrityFailed, found, err)
		}
	}
	if path != ":memory:" {
		if _, err := database.ExecContext(context.Background(), "PRAGMA journal_mode = WAL"); err != nil {
			return closeOnError(StatusUnavailable, CurrentSchemaVersion, err)
		}
		tx, err := database.BeginTx(context.Background(), nil)
		if err != nil {
			return closeOnError(StatusUnavailable, CurrentSchemaVersion, err)
		}
		if err := tx.Commit(); err != nil {
			return closeOnError(StatusUnavailable, CurrentSchemaVersion, err)
		}
		if err := restrictLiveDatabaseFiles(path); err != nil {
			return closeOnError(StatusUnavailable, CurrentSchemaVersion, err)
		}
	}
	var schemaVersion int
	if err := database.QueryRow(`PRAGMA schema_version`).Scan(&schemaVersion); err != nil {
		return closeOnError(StatusUnavailable, CurrentSchemaVersion, err)
	}
	result := &DB{SQL: database, Path: path, Status: StatusReady, reviewVerifiedSchemaVersion: schemaVersion}
	if initializedHere {
		result.establishReviewGenesis()
	}
	return result, nil
}

func (db *DB) Close() error {
	if db == nil || db.SQL == nil {
		return nil
	}
	db.releaseReviewCommitHook()
	err := db.SQL.Close()
	db.reviewPrefixMemo.mu.Lock()
	db.reviewPrefixMemo.committed = nil
	db.reviewPrefixMemo.pending = nil
	db.reviewPrefixMemo.generation++
	db.reviewPrefixMemo.mu.Unlock()
	db.SQL = nil
	return err
}

func (db *DB) Verify(ctx context.Context) error {
	if db == nil || db.SQL == nil {
		return errors.New("database is not open")
	}
	return verifySchema(ctx, db.SQL)
}

func (db *DB) WithTx(ctx context.Context, fn func(*sql.Tx) error) error {
	if db == nil || db.SQL == nil {
		return errors.New("database is not open")
	}
	tx, err := db.SQL.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	committed := false
	defer func() {
		if !committed {
			_ = tx.Rollback()
		}
	}()
	if err := validateReconciliationLinkTx(ctx, tx); err != nil {
		return err
	}
	linkCount, err := reconciliationLinkCountTx(ctx, tx)
	if err != nil {
		return err
	}
	if err := fn(tx); err != nil {
		return mapSQLiteError(err)
	}
	if err := finishReconciliationLinkTx(ctx, tx, linkCount); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return mapSQLiteError(err)
	}
	committed = true
	return nil
}

func databaseExists(path string) (bool, error) {
	if path == ":memory:" {
		return false, nil
	}
	info, err := os.Stat(path)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return true, err
	}
	if info.IsDir() {
		return true, errors.New("database path is a directory")
	}
	return true, nil
}

func readSchemaIdentity(ctx context.Context, q schemaQuery) (application, version int, err error) {
	err = q.QueryRowContext(ctx, `SELECT application_id, user_version FROM pragma_application_id(), pragma_user_version()`).Scan(&application, &version)
	return
}

func unsupportedSchema(application, version int) BootstrapStatus {
	if application == applicationID && version > CurrentSchemaVersion {
		return StatusUnsupportedFuture
	}
	if application != applicationID || version != CurrentSchemaVersion {
		return StatusIncompatibleDatabase
	}
	return ""
}

func restrictLiveDatabaseFiles(path string) error {
	if path == "" || path == ":memory:" {
		return nil
	}
	for _, file := range []string{path, path + "-wal", path + "-shm"} {
		if err := os.Chmod(file, 0o600); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return nil
}

// currentCoreSchemaFiles is shared by schema creation and review certification.
var currentCoreSchemaFiles = [...]string{"schema.sql", "review_schema.sql", "product_access_schema.sql", "product_access_triggers.sql"}

// createCurrentSchema installs the complete schema in one transaction.
func createCurrentSchema(ctx context.Context, tx *sql.Tx) error {
	for _, file := range currentCoreSchemaFiles {
		raw, err := schemaFS.ReadFile(file)
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, string(raw)); err != nil {
			return err
		}
	}
	if err := installFinancialSourceTracking(ctx, tx); err != nil {
		return err
	}
	if err := installReviewTemporalSchema(ctx, tx); err != nil {
		return err
	}
	if err := installAgentClosureSchema(ctx, tx); err != nil {
		return err
	}
	_, err := tx.ExecContext(ctx, fmt.Sprintf("PRAGMA application_id=%d; PRAGMA user_version=%d", applicationID, CurrentSchemaVersion))
	return err
}
