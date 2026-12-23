// Management sessions are explicitly writable. The overview-only ABI continues
// to open a separate read-only connection, including during snapshot verification.
package main

/*
#include "NestSaldoBridge.h"
*/
import "C"

import (
	"context"
	"errors"
	"log/slog"
	"os"
	"sync"
	"sync/atomic"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/maintenance"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/reconciliation"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/diagnostics"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/appports"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/marketdata"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/mcpserver"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

// The native process has one ledger, one logger and one MCP listener.
var managementOwner sync.Mutex

type managementSession struct {
	pendingBackup   *backupReplacement
	cancelReports   func()
	revision        atomic.Uint64
	reportRevision  atomic.Uint64
	database        string
	emptyFile       os.FileInfo
	timezone        string
	app             *application.Service
	ledger          *history.Service
	maintenance     *maintenance.Service
	reconciliation  *reconciliation.Service
	store           *settings.Store
	recovery        *application.Recovery
	mcp             *mcpserver.Service
	restartRequired bool
	log             *diagnostics.Log
	previousLogger  *slog.Logger
	unlock          func() error
}

func openManagement(database, preferences string) (*session, error) {
	s, _, err := openLedgerSession(database, preferences, "", false)
	return s, err
}

func lockManagement(database string) (func() error, error) {
	if !managementOwner.TryLock() {
		return nil, failure("ledger_in_use", "", "another ledger session is active")
	}
	unlock, err := backup.AcquireInstanceLock(database)
	if err != nil {
		managementOwner.Unlock()
		if errors.Is(err, backup.ErrAlreadyRunning) {
			return nil, failure("ledger_in_use", "", "another ledger session is active")
		}
		return nil, failure("ledger_unavailable", "databasePath", "the ledger lock could not be opened")
	}
	return func() error {
		defer managementOwner.Unlock()
		return unlock()
	}, nil
}

func (m *managementSession) start(db *sqlite.DB, repo *sqlite.Repository, populated bool) (*session, error) {
	config := sqlite.NewConfigurationRepository(db)
	if err := m.store.Attach(config); err != nil {
		return nil, failure("preferences_unavailable", "", "ledger preferences unavailable")
	}
	prefs, err := m.store.Load()
	if err != nil {
		return nil, err
	}
	providers := application.NewMarketDataRegistryWithDefault(application.FrankfurterProviderKey,
		marketdata.NewFrankfurterProvider(nil), marketdata.NewYahooChartProvider(),
		marketdata.NewCoinGeckoProvider(func() (string, error) {
			p, err := m.store.Load()
			return p.CoinGeckoAPIKey, err
		}, nil))
	app := application.NewService(repo, providers)
	appports.Wire(app)
	appports.AttachSQLiteHistory(app, repo)
	app.SetLiveDatabasePath(m.database)
	if err := app.SetFXProvider(prefs.FXProvider); err != nil {
		return nil, err
	}
	app.SetQuoteCacheTTL(prefs.QuoteCacheTTLDuration())
	app.SetUILanguage(string(settings.ResolveLanguage(prefs.Language, os.Getenv("LANG"))))
	log := diagnostics.New(m.store.LogPath())
	if err := log.Configure(prefs.LogLevel); err != nil {
		return nil, failure("preferences_unavailable", "", "could not configure diagnostics")
	}
	m.store.ConfigureLogging = log.Configure
	m.app = app
	m.ledger = history.NewService(app)
	m.maintenance = maintenance.NewService(app)
	m.reconciliation = reconciliation.NewService(app)
	m.log = log
	m.previousLogger = slog.Default()
	slog.SetDefault(log.Logger())
	notifyChanged := func() { m.revision.Add(1) }
	app.SetMarketDataChangedListener(notifyChanged)
	m.mcp = mcpserver.New(app, mcpserver.Directory(m.store.Path, m.database), notifyChanged, config)
	m.mcp.SetReconciliationChanged(notifyChanged)
	m.recovery = application.NewRecovery(m.database, backup.NewRuntime(), app)
	m.recovery.SetBeforeRestore(func(ctx context.Context) error {
		m.stopReports()
		if err := m.mcp.RevokeForRestore(ctx); err != nil {
			return err
		}
		m.mcp.Close()
		m.app.CancelMarketDataSyncAndWait()
		return nil
	})
	if populated {
		m.startReports(prefs)
		if err := m.mcp.Resume(); err != nil {
			// Status retains the specific startup failure so Settings can repair it.
			slog.Warn("external MCP could not resume")
		}
	}
	return &session{db: db, portfolio: portfolio.NewService(app), management: m}, nil
}

func (m *managementSession) shutdown() {
	defer m.recovery.Shutdown()
	if m.app == nil {
		return
	}
	m.stopReports()
	m.mcp.Close()
	m.app.QuiesceWritesForShutdown()
	m.app.CancelMarketDataSyncAndWait()
	slog.SetDefault(m.previousLogger)
	_ = m.log.Close()
}

//export nestsaldo_open_management
func nestsaldo_open_management(version C.uint32_t, databasePath, settingsPath C.nestsaldo_text, handle *C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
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
		s, err := openManagement(database, preferences)
		if err != nil {
			return nil, err
		}
		return registerSession(s, handle)
	})
}

func withManagement(handle C.uint64_t, operation func(*managementSession) (any, error)) (any, error) {
	return withManagementSession(handle, func(m *managementSession) (any, error) {
		if m.app == nil {
			return nil, failure("onboarding_required", "", "complete ledger setup first")
		}
		return operation(m)
	})
}

func withManagementSession(handle C.uint64_t, operation func(*managementSession) (any, error)) (any, error) {
	return withOpenSession(handle, func(s *session) (any, error) {
		if s.management == nil {
			return nil, failure("session_closed", "", "writable ledger session required")
		}
		return operation(s.management)
	})
}
