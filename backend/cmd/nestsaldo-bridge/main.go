// Package main is the native app's versioned, in-process C ABI.
package main

/*
#include "NestSaldoBridge.h"
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"unicode/utf8"
	"unsafe"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

type session struct {
	mu         sync.Mutex
	db         *sqlite.DB
	portfolio  *portfolio.Service
	management *managementSession
}

var registry = struct {
	sync.Mutex
	last     uint64
	sessions map[uint64]*session
}{sessions: make(map[uint64]*session)}

func failure(code, field, message string) *apierror.WireError {
	return &apierror.WireError{Code: code, Field: field, Message: message}
}

func readText(text C.nestsaldo_text, max uint, field string) (string, error) {
	if text.data == nil || text.length == 0 || uint64(text.length) > uint64(max) {
		return "", failure("validation", field, "invalid text argument")
	}
	value := string(unsafe.Slice((*byte)(unsafe.Pointer(text.data)), int(text.length)))
	if !utf8.ValidString(value) || strings.ContainsRune(value, 0) {
		return "", failure("validation", field, "invalid UTF-8 text argument")
	}
	return value, nil
}

func readFlag(value C.uint8_t, field string) (bool, error) {
	if value > 1 {
		return false, failure("validation", field, "expected a boolean")
	}
	return value == 1, nil
}

func pathArgument(text C.nestsaldo_text, field string) (string, error) {
	path, err := readText(text, 4096, field)
	if err != nil {
		return "", err
	}
	if !filepath.IsAbs(path) {
		return "", failure("validation", field, "an absolute path is required")
	}
	return path, nil
}

func respond(out *C.nestsaldo_buffer, operation func() (any, error)) (status C.int32_t) {
	if out == nil || out.data != nil || out.length != 0 {
		return C.NESTSALDO_NO_RESPONSE
	}
	defer func() {
		if recover() != nil {
			status = encodeResponse(out, failure("internal", "", "an unexpected error occurred"), C.NESTSALDO_ERROR)
		}
	}()
	value, err := operation()
	if err != nil {
		var wire *apierror.WireError
		if !errors.As(err, &wire) {
			errors.As(apierror.Wrap(err), &wire)
		}
		return encodeResponse(out, wire, C.NESTSALDO_ERROR)
	}
	if value == nil {
		return C.NESTSALDO_OK
	}
	return encodeResponse(out, value, C.NESTSALDO_OK)
}

func encodeResponse(out *C.nestsaldo_buffer, value any, status C.int32_t) C.int32_t {
	data, err := jsoncodec.Marshal(value)
	if err != nil {
		return C.NESTSALDO_NO_RESPONSE
	}
	out.data = (*C.uint8_t)(C.CBytes(data))
	out.length = C.size_t(len(data))
	return status
}

//export nestsaldo_abi_version
func nestsaldo_abi_version() C.uint32_t { return C.NESTSALDO_ABI_VERSION }

//export nestsaldo_open
func nestsaldo_open(version C.uint32_t, databasePath, settingsPath C.nestsaldo_text, handle *C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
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
		if !separateLedgerPaths(database, preferences) {
			return nil, failure("preferences_unavailable", "settingsPath", "database and preferences paths must be separate")
		}
		info, err := os.Lstat(preferences)
		if err != nil || !info.Mode().IsRegular() {
			return nil, failure("preferences_unavailable", "settingsPath", "preferences file is unavailable")
		}
		_, state, err := settings.NewStore(preferences).LoadWithStatus()
		if err != nil || state != settings.LoadStatusClean {
			return nil, failure("preferences_unavailable", "settingsPath", "preferences file is invalid")
		}
		info, err = os.Lstat(database)
		if err != nil || !info.Mode().IsRegular() {
			return nil, failure("ledger_unavailable", "databasePath", "ledger file is unavailable")
		}
		db, err := sqlite.OpenReadOnlyForVerify(database)
		if err != nil {
			return nil, failure("ledger_unavailable", "databasePath", "native ledger could not be opened")
		}
		app := application.NewService(sqlite.NewRepository(db))
		provider, ttl, err := settings.ReadValuationPreferences(sqlite.NewConfigurationRepository(db))
		if err != nil {
			_ = db.Close()
			return nil, failure("preferences_unavailable", "", "ledger valuation settings unavailable")
		}
		if err := app.SetStoredFXProvider(provider); err != nil {
			_ = db.Close()
			return nil, err
		}
		app.SetQuoteCacheTTL(ttl)
		s := &session{db: db, portfolio: portfolio.NewService(app)}
		return registerSession(s, handle)
	})
}

func registerSession(s *session, handle *C.uint64_t) (any, error) {
	registry.Lock()
	defer registry.Unlock()
	if registry.last == ^uint64(0) {
		_ = s.close()
		return nil, failure("unavailable", "", "session capacity exhausted")
	}
	registry.last++
	registry.sessions[registry.last] = s
	*handle = C.uint64_t(registry.last)
	return nil, nil
}

func (s *session) close() (err error) {
	if s.management != nil {
		unlock := s.management.unlock
		defer func() { err = errors.Join(err, unlock()) }()
		s.management.shutdown()
		s.management = nil
	}
	if s.db != nil {
		err = s.db.Close()
		s.db = nil
	}
	return err
}

func withOpenSession(handle C.uint64_t, operation func(*session) (any, error)) (any, error) {
	registry.Lock()
	s := registry.sessions[uint64(handle)]
	registry.Unlock()
	if s == nil {
		return nil, failure("session_closed", "", "ledger session is closed")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil && s.management == nil {
		return nil, failure("session_closed", "", "ledger session is closed")
	}
	if s.management != nil && s.management.restartRequired {
		return nil, failure("restart_required", "", "reopen the ledger after setup or restore")
	}
	return operation(s)
}

func withSession(handle C.uint64_t, read func(*portfolio.Service) (any, error)) (any, error) {
	return withOpenSession(handle, func(s *session) (any, error) {
		if s.portfolio == nil {
			return nil, failure("onboarding_required", "", "complete ledger setup first")
		}
		return read(s.portfolio)
	})
}

//export nestsaldo_overview
func nestsaldo_overview(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withSession(handle, func(p *portfolio.Service) (any, error) {
			return p.NativeOverview(context.Background(), account.AccountFilterRequest{})
		})
	})
}

//export nestsaldo_overview_summaries
func nestsaldo_overview_summaries(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withSession(handle, func(p *portfolio.Service) (any, error) {
			return p.OverviewSummaries(context.Background())
		})
	})
}

//export nestsaldo_net_worth_trend
func nestsaldo_net_worth_trend(handle C.uint64_t, trendRange C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withSession(handle, func(p *portfolio.Service) (any, error) {
			value, err := readText(trendRange, 64, "range")
			if err != nil {
				return nil, err
			}
			return p.NetWorthTrend(application.WithReadOnlyTrend(context.Background()), value)
		})
	})
}

//export nestsaldo_close
func nestsaldo_close(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		registry.Lock()
		s := registry.sessions[uint64(handle)]
		delete(registry.sessions, uint64(handle))
		registry.Unlock()
		if s == nil {
			return nil, nil
		}
		s.mu.Lock()
		defer s.mu.Unlock()
		return nil, s.close()
	})
}

//export nestsaldo_release
func nestsaldo_release(buffer *C.nestsaldo_buffer) {
	if buffer != nil {
		C.free(unsafe.Pointer(buffer.data))
		buffer.data = nil
		buffer.length = 0
	}
}

func main() {}
