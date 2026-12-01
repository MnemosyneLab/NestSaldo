// Management sessions are explicitly writable. The overview-only ABI continues
// to open a separate read-only connection, including during snapshot verification.
package main

/*
#include "NestworthBridge.h"
*/
import "C"

import (
	"log/slog"
	"os"
	"sync"
	"sync/atomic"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/diagnostics"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/appports"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/marketdata"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/mcpserver"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
)

// The native process has one ledger, one logger and one MCP listener.
var managementOwner sync.Mutex

type managementSession struct {
	pendingBackup   *backupReplacement
	revision        atomic.Uint64
	app             *application.Service
	store           *settings.Store
	recovery        *application.Recovery
	mcp             *mcpserver.Service
	restartRequired bool
	log             *diagnostics.Log
	previousLogger  *slog.Logger
	unlock          func() error
}

func openManagement(database, preferences string) (*session, error) {
	if !managementOwner.TryLock() {
		return nil, failure("ledger_in_use", "", "another ledger session is active")
	}
	started := false
	defer func() {
		if !started {
			managementOwner.Unlock()
		}
	}()
	store := settings.NewStore(preferences)
	info, err := os.Stat(preferences)
	if err != nil || !info.Mode().IsRegular() {
		return nil, failure("preferences_unavailable", "settingsPath", "preferences file is unavailable")
	}
	if _, state, err := store.LoadWithStatus(); err != nil || state != settings.LoadStatusClean {
		return nil, failure("preferences_unavailable", "settingsPath", "preferences file is invalid")
	}
	unlock, err := backup.AcquireInstanceLock(database)
	if err != nil {
		return nil, failure("ledger_in_use", "", "could not acquire the ledger lock")
	}
	defer func() {
		if !started {
			_ = unlock()
		}
	}()
	if err := backup.ReconcileOnStartup(database, store); err != nil {
		return nil, err
	}
	info, err = os.Stat(database)
	if err != nil || !info.Mode().IsRegular() {
		return nil, failure("ledger_unavailable", "databasePath", "existing ledger required")
	}
	db, err := sqlite.Open(database)
	if err != nil {
		return nil, failure("ledger_unavailable", "databasePath", "native ledger could not be opened")
	}
	defer func() {
		if !started {
			_ = db.Close()
		}
	}()
	config := sqlite.NewConfigurationRepository(db)
	if err := store.Attach(config); err != nil {
		return nil, failure("preferences_unavailable", "", "ledger preferences unavailable")
	}
	prefs, err := store.Load()
	if err != nil {
		return nil, err
	}
	providers := application.NewMarketDataRegistryWithDefault(application.FrankfurterProviderKey,
		marketdata.NewFrankfurterProvider(nil), marketdata.NewYahooChartProvider(),
		marketdata.NewCoinGeckoProvider(func() (string, error) {
			p, err := store.Load()
			return p.CoinGeckoAPIKey, err
		}, nil))
	repo := sqlite.NewRepository(db)
	app := application.NewService(repo, providers)
	appports.Wire(app)
	appports.AttachSQLiteHistory(app, repo)
	app.SetLiveDatabasePath(database)
	if err := app.SetFXProvider(prefs.FXProvider); err != nil {
		return nil, err
	}
	app.SetQuoteCacheTTL(prefs.QuoteCacheTTLDuration())
	app.SetUILanguage(string(settings.ResolveLanguage(prefs.Language, os.Getenv("LANG"))))
	log := diagnostics.New(store.LogPath())
	if err := log.Configure(prefs.LogLevel); err != nil {
		return nil, failure("preferences_unavailable", "", "could not configure diagnostics")
	}
	store.ConfigureLogging = log.Configure
	m := &managementSession{app: app, store: store, log: log, previousLogger: slog.Default(), unlock: unlock}
	slog.SetDefault(log.Logger())
	notifyChanged := func() { m.revision.Add(1) }
	m.mcp = mcpserver.New(app, mcpserver.Directory(preferences, database), notifyChanged, config)
	m.mcp.SetReconciliationChanged(notifyChanged)
	m.recovery = application.NewRecovery(database, backup.NewRuntime(), app)
	m.recovery.SetBeforeRestore(m.mcp.RevokeForRestore)
	if err := m.mcp.Resume(); err != nil {
		// Status retains the specific startup failure so Settings can repair it.
		slog.Warn("external MCP could not resume")
	}
	started = true
	return &session{db: db, portfolio: portfolio.NewService(app), management: m}, nil
}

func (m *managementSession) shutdown() {
	m.app.QuiesceWritesForShutdown()
	m.app.CancelMarketDataSyncAndWait()
	m.mcp.Close()
	m.recovery.Shutdown()
	slog.SetDefault(m.previousLogger)
	_ = m.log.Close()
}

//export nw_open_management
func nw_open_management(version C.uint32_t, databasePath, settingsPath C.nw_text, handle *C.uint64_t, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		if handle == nil {
			return nil, failure("validation", "session", "session output is required")
		}
		*handle = 0
		if version != C.NW_ABI_VERSION {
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
		s, err := openManagement(database, preferences)
		if err != nil {
			return nil, err
		}
		return registerSession(s, handle)
	})
}

func withManagement(handle C.uint64_t, operation func(*managementSession) (any, error)) (any, error) {
	registry.Lock()
	s := registry.sessions[uint64(handle)]
	registry.Unlock()
	if s != nil {
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.management != nil {
			if s.management.restartRequired {
				return nil, failure("restart_required", "", "reopen the ledger after restore")
			}
			return operation(s.management)
		}
	}
	return nil, failure("session_closed", "", "writable ledger session required")
}
