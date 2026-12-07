package main

/*
#include "NestSaldoBridge.h"
*/
import "C"

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

type startupInfo struct {
	State               string   `json:"state"`
	SupportedCurrencies []string `json:"supportedCurrencies,omitempty"`
	DefaultCurrency     string   `json:"defaultCurrency,omitempty"`
	Timezone            string   `json:"timezone,omitempty"`
	HistoryStartDate    string   `json:"historyStartDate,omitempty"`
}

var databaseSidecars = [...]string{"-wal", "-shm", "-journal"}

func openStartup(database, preferences, systemTimezone string) (*session, startupInfo, error) {
	return openLedgerSession(database, preferences, systemTimezone, true)
}

func openLedgerSession(database, preferences, systemTimezone string, startup bool) (*session, startupInfo, error) {
	ctx := context.Background()
	if !separateLedgerPaths(database, preferences) {
		return nil, startupInfo{}, failure("preferences_unavailable", "settingsPath", "database and preferences paths must be separate")
	}
	unlock, err := lockManagement(database)
	if err != nil {
		return nil, startupInfo{}, err
	}
	keepLock := false
	defer func() {
		if !keepLock {
			_ = unlock()
		}
	}()
	store := settings.NewStore(preferences)
	if _, err := readStartupPreferences(store, startup); err != nil {
		return nil, startupInfo{}, err
	}
	if err := backup.ReconcileOnStartup(database, store); err != nil {
		return nil, startupInfo{}, err
	}
	file, err := checkedLedgerFile(database)
	if err != nil {
		return nil, startupInfo{}, err
	}
	m := &managementSession{database: database, store: store, unlock: unlock}
	empty := file == nil
	if !empty && startup {
		if err := sqlite.UpgradeLedgerForStartup(ctx, database); err != nil {
			return nil, startupInfo{}, ledgerInspectionError(err)
		}
		empty, err = needsOnboarding(ctx, database)
		if err != nil {
			return nil, startupInfo{}, err
		}
	}
	if !empty {
		db, err := sqlite.OpenExisting(database)
		if err != nil {
			return nil, startupInfo{}, failure("ledger_unavailable", "databasePath", "native ledger could not be opened")
		}
		keepDB := false
		defer func() {
			if !keepDB {
				_ = db.Close()
			}
		}()
		repo := sqlite.NewRepository(db)
		current, err := repo.Household(ctx)
		if err != nil {
			return nil, startupInfo{}, failure("ledger_unavailable", "databasePath", "household could not be read")
		}
		if current == nil && startup {
			return nil, startupInfo{}, failure("ledger_unavailable", "databasePath", "the ledger changed during startup")
		}
		s, err := m.start(db, repo, current != nil)
		if err != nil {
			return nil, startupInfo{}, err
		}
		keepDB = true
		keepLock = true
		return s, startupInfo{State: "ready"}, nil
	}
	if !startup {
		return nil, startupInfo{}, failure("ledger_unavailable", "databasePath", "existing ledger required")
	}
	value, err := readStartupPreferences(store, true)
	if err != nil {
		return nil, startupInfo{}, err
	}
	zone, location := resolveStartupTimezone(systemTimezone)
	m.emptyFile = file
	m.timezone = zone
	m.recovery = application.NewRecovery(database, backup.NewRuntime(), nil)
	m.recovery.SetBeforeRestore(m.requireEmptyLedger)
	keepLock = true
	return &session{management: m}, startupInfo{
		State: "empty", SupportedCurrencies: settings.SupportedCurrencies(),
		DefaultCurrency: value.Currency, Timezone: zone,
		HistoryStartDate: time.Now().In(location).Format(time.DateOnly),
	}, nil
}

func separateLedgerPaths(database, preferences string) bool {
	// Resolve existing parents so aliases cannot select the same initially
	// absent file. Existing leaf symlinks are also rejected on open.
	canonical := func(path string) string {
		path = filepath.Clean(path)
		if parent, err := filepath.EvalSymlinks(filepath.Dir(path)); err == nil {
			return filepath.Join(parent, filepath.Base(path))
		}
		return path
	}
	database, preferences = canonical(database), canonical(preferences)
	reserved := []string{
		database, filepath.Join(filepath.Dir(database), backup.StagingName(database)),
		backup.JournalPath(database), backup.StatusPath(database), database + ".instance-lock",
	}
	for _, suffix := range databaseSidecars {
		reserved = append(reserved, database+suffix)
	}
	for _, path := range reserved {
		if strings.EqualFold(path, preferences) {
			return false
		}
	}
	db, dbErr := os.Stat(database)
	prefs, prefsErr := os.Stat(preferences)
	return dbErr != nil || prefsErr != nil || !os.SameFile(db, prefs)
}

func readStartupPreferences(store *settings.Store, acceptMissing bool) (settings.Settings, error) {
	info, err := os.Lstat(store.Path)
	if err != nil && !errors.Is(err, os.ErrNotExist) || err == nil && !info.Mode().IsRegular() {
		return settings.Settings{}, failure("preferences_unavailable", "settingsPath", "preferences file is unavailable")
	}
	prefs, status, err := store.LoadWithStatus()
	if err != nil || status != settings.LoadStatusClean && !(acceptMissing && status == settings.LoadStatusMissing) {
		return settings.Settings{}, failure("preferences_unavailable", "settingsPath", "preferences file is invalid")
	}
	return prefs, nil
}

func checkedLedgerFile(path string) (os.FileInfo, error) {
	info, err := os.Lstat(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) || err == nil && !info.Mode().IsRegular() {
		return nil, failure("ledger_unavailable", "databasePath", "database file is unavailable")
	}
	for _, suffix := range databaseSidecars {
		sidecar, err := os.Lstat(path + suffix)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil || info == nil || !sidecar.Mode().IsRegular() {
			return nil, failure("ledger_unavailable", "databasePath", "database sidecar state is invalid")
		}
	}
	return info, nil
}

func resolveStartupTimezone(system string) (string, *time.Location) {
	zone := strings.TrimSpace(system)
	if zone != "" && zone != settings.TimezoneSystem && zone != "Local" {
		if location, err := time.LoadLocation(zone); err == nil {
			return zone, location
		}
	}
	return "UTC", time.UTC
}

func needsOnboarding(ctx context.Context, path string) (bool, error) {
	empty, err := sqlite.NeedsOnboarding(ctx, path)
	if err != nil {
		return false, ledgerInspectionError(err)
	}
	return empty, nil
}

func ledgerInspectionError(err error) error {
	var problem *domain.Error
	if errors.As(err, &problem) && problem.Code == domain.ErrDatabaseIntegrityFailed {
		return failure("ledger_unavailable", "databasePath", problem.Message)
	}
	return failure("ledger_unavailable", "databasePath", "native ledger could not be read")
}

func (m *managementSession) checkEmptyFiles() error {
	if m.app != nil || m.restartRequired {
		return failure("conflict", "", "the ledger is already set up")
	}
	current, err := checkedLedgerFile(m.database)
	if err != nil {
		return err
	}
	if (current == nil) != (m.emptyFile == nil) || current != nil && !os.SameFile(current, m.emptyFile) {
		return failure("conflict", "", "the ledger changed during setup")
	}
	if _, err := os.Lstat(backup.JournalPath(m.database)); !errors.Is(err, os.ErrNotExist) {
		return failure("ledger_unavailable", "databasePath", "a restore is pending")
	}
	return nil
}

func (m *managementSession) requireEmptyLedger(ctx context.Context) error {
	if err := m.checkEmptyFiles(); err != nil {
		return err
	}
	if _, err := readStartupPreferences(m.store, true); err != nil {
		return err
	}
	if m.emptyFile == nil {
		return nil
	}
	empty, err := needsOnboarding(ctx, m.database)
	if err != nil {
		return err
	}
	if !empty {
		return failure("conflict", "", "the ledger changed during setup")
	}
	return nil
}

func (m *managementSession) completeOnboarding(ctx context.Context, request household.CompleteOnboardingRequest) error {
	if err := m.checkEmptyFiles(); err != nil {
		return err
	}
	prefs, err := readStartupPreferences(m.store, true)
	if err != nil {
		return err
	}
	if strings.TrimSpace(request.Timezone) == "" {
		request.Timezone = m.timezone
	}
	initLedger := func(db *sqlite.DB) error {
		app := application.NewService(sqlite.NewOnboardingRepository(db))
		app.SetUILanguage(string(settings.ResolveLanguage(prefs.Language, os.Getenv("LANG"))))
		return household.NewService(app).CompleteOnboarding(ctx, request)
	}
	if m.emptyFile == nil {
		if err := m.installNewLedger(initLedger); err != nil {
			return err
		}
	} else {
		db, err := sqlite.OpenExisting(m.database)
		if err != nil {
			return failure("ledger_unavailable", "databasePath", "native ledger could not be opened")
		}
		defer db.Close()
		if err := initLedger(db); err != nil {
			return err
		}
	}
	m.restartRequired = true
	m.recovery.Shutdown()
	return nil
}

func (m *managementSession) installNewLedger(initialize func(*sqlite.DB) error) error {
	// Keep an absent live path unchanged until the complete ledger is durable.
	dir, err := os.MkdirTemp(filepath.Dir(m.database), ".nestsaldo-create-")
	if err != nil {
		return failure("ledger_unavailable", "databasePath", "the ledger could not be staged")
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "ledger.sqlite")
	db, err := sqlite.Open(path)
	if err != nil {
		return failure("ledger_unavailable", "databasePath", "the ledger could not be staged")
	}
	defer db.Close()
	initErr := initialize(db)
	closeErr := db.Close()
	if initErr != nil {
		return initErr
	}
	if closeErr != nil {
		return failure("ledger_unavailable", "databasePath", "the new ledger could not be saved")
	}
	for _, suffix := range databaseSidecars {
		if _, err := os.Lstat(path + suffix); !errors.Is(err, os.ErrNotExist) {
			return failure("ledger_unavailable", "databasePath", "the new ledger could not be saved without sidecars")
		}
	}
	if err := m.checkEmptyFiles(); err != nil {
		return err
	}
	if err := os.Link(path, m.database); errors.Is(err, os.ErrExist) {
		return failure("conflict", "", "the ledger appeared during setup")
	} else if err != nil {
		return failure("ledger_unavailable", "databasePath", "the new ledger could not be installed")
	}
	if parent, err := os.Open(filepath.Dir(m.database)); err == nil {
		_ = parent.Sync()
		_ = parent.Close()
	}
	return nil
}

//export nestsaldo_open_startup
func nestsaldo_open_startup(version C.uint32_t, databasePath, settingsPath, systemTimezone C.nestsaldo_text, handle *C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		if handle == nil {
			return nil, failure("validation", "session", "session output is required")
		}
		*handle = 0
		if version != C.NESTSALDO_ABI_VERSION {
			return nil, failure("unsupported_abi", "", "unsupported bridge ABI version")
		}
		database, err := pathArgument(databasePath, "databasePath")
		if err != nil {
			return nil, err
		}
		preferences, err := pathArgument(settingsPath, "settingsPath")
		if err != nil {
			return nil, err
		}
		zone := ""
		if systemTimezone.length != 0 {
			zone, err = readText(systemTimezone, 256, "timezone")
			if err != nil {
				return nil, err
			}
		}
		s, info, err := openStartup(database, preferences, zone)
		if err != nil {
			return nil, err
		}
		if _, err := registerSession(s, handle); err != nil {
			return nil, err
		}
		return info, nil
	})
}

//export nestsaldo_complete_onboarding
func nestsaldo_complete_onboarding(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		request, err := readText(payload, 16384, "request")
		if err != nil {
			return nil, err
		}
		var input household.CompleteOnboardingRequest
		if err := jsoncodec.Unmarshal([]byte(request), &input); err != nil {
			return nil, failure("validation", "request", "invalid onboarding request")
		}
		return withManagementSession(handle, func(m *managementSession) (any, error) {
			return nil, m.completeOnboarding(context.Background(), input)
		})
	})
}
