// Management sessions are explicitly writable. The overview-only ABI continues
// to open a separate read-only connection, including during snapshot verification.
package main

/*
#include "NestworthBridge.h"
*/
import "C"

import (
	"os"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
)

type managementSession struct {
	app    *application.Service
	store  *settings.Store
	unlock func() error
}

func openManagement(database, preferences string) (*session, error) {
	info, err := os.Stat(preferences)
	if err != nil || !info.Mode().IsRegular() {
		return nil, failure("preferences_unavailable", "settingsPath", "preferences file is unavailable")
	}
	store := settings.NewStore(preferences)
	if _, state, err := store.LoadWithStatus(); err != nil || state != settings.LoadStatusClean {
		return nil, failure("preferences_unavailable", "settingsPath", "preferences file is invalid")
	}
	info, err = os.Stat(database)
	if err != nil || !info.Mode().IsRegular() {
		return nil, failure("ledger_unavailable", "databasePath", "existing ledger required")
	}
	unlock, err := backup.AcquireInstanceLock(database)
	if err != nil {
		return nil, failure("ledger_in_use", "", "could not acquire the ledger lock")
	}
	db, err := sqlite.Open(database)
	if err != nil {
		_ = unlock()
		return nil, failure("ledger_unavailable", "databasePath", "native ledger could not be opened")
	}
	app := application.NewService(sqlite.NewRepository(db))
	management := &managementSession{app: app, store: store, unlock: unlock}
	return &session{db: db, portfolio: portfolio.NewService(app), management: management}, nil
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
			return operation(s.management)
		}
	}
	return nil, failure("session_closed", "", "writable ledger session required")
}
