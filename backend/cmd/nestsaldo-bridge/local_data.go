package main

/*
#include "NestSaldoLocalData.h"
*/
import "C"

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/data"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/recovery"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type localBackupState struct {
	Last          data.BackupStatusDTO `json:"last"`
	SuggestedName string               `json:"suggestedName"`
}

type backupReplacement struct {
	path string
	info os.FileInfo
}

func localOperation(handle C.uint64_t, out *C.nestsaldo_buffer, operation func(*managementSession) (any, error)) C.int32_t {
	return respond(out, func() (any, error) { return withManagement(handle, operation) })
}

func localRecoveryOperation(handle C.uint64_t, out *C.nestsaldo_buffer, operation func(*managementSession) (any, error)) C.int32_t {
	return respond(out, func() (any, error) { return withManagementSession(handle, operation) })
}

//export nestsaldo_local_backup_status
func nestsaldo_local_backup_status(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return localOperation(handle, out, func(m *managementSession) (any, error) {
		last, err := data.NewService(m.app, m.store, nil, nil).LastBackupStatus()
		return localBackupState{Last: last, SuggestedName: m.app.DefaultBackupFileName()}, err
	})
}

//export nestsaldo_local_create_backup
func nestsaldo_local_create_backup(handle C.uint64_t, selected C.nestsaldo_text, confirmedReplace C.uint8_t, out *C.nestsaldo_buffer) C.int32_t {
	return localOperation(handle, out, func(m *managementSession) (any, error) {
		path, err := pathArgument(selected, "path")
		if err != nil {
			return nil, err
		}
		// Appending the extension here could write to a different file than
		// the one confirmed by the native panel.
		if !strings.HasSuffix(strings.ToLower(path), application.BackupFileExt) || confirmedReplace > 1 {
			return nil, failure("validation", "destination", "invalid backup destination or replacement flag")
		}
		previous := m.pendingBackup
		m.pendingBackup = nil
		service := data.NewService(m.app, m.store, nil, nil)
		if confirmedReplace == 1 {
			if previous == nil || previous.path != path {
				return nil, failure("conflict", "backupDestination", "select the file again before replacing it")
			}
			return service.CreateAt(path, previous.info)
		}
		info, err := os.Lstat(path)
		if os.IsNotExist(err) {
			return service.CreateAt(path, nil)
		}
		if err != nil || !info.Mode().IsRegular() {
			return nil, failure("validation", "destination", "choose a regular backup file")
		}
		m.pendingBackup = &backupReplacement{path: path, info: info}
		return data.BackupResultDTO{Cancelled: true, FileName: filepath.Base(path)}, nil
	})
}

//export nestsaldo_local_inspect_backup
func nestsaldo_local_inspect_backup(handle C.uint64_t, selected C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return localRecoveryOperation(handle, out, func(m *managementSession) (any, error) {
		path, err := pathArgument(selected, "path")
		if err != nil {
			return nil, err
		}
		preview, err := m.inspectLocalBackup(context.Background(), path)
		return recovery.PreviewDTO(preview), err
	})
}

func (m *managementSession) inspectLocalBackup(ctx context.Context, path string) (application.RestorePreview, error) {
	preview, err := m.recovery.InspectBackup(ctx, path)
	if err != nil {
		return application.RestorePreview{}, err
	}
	if m.app == nil && strings.TrimSpace(preview.BackupHousehold) == "" {
		m.recovery.DiscardPreview(preview.Token)
		return application.RestorePreview{}, &domain.Error{Code: domain.ErrBackupIntegrityFailed, Message: "backup does not contain a household"}
	}
	return preview, nil
}

//export nestsaldo_local_discard_preview
func nestsaldo_local_discard_preview(handle C.uint64_t, token C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return localRecoveryOperation(handle, out, func(m *managementSession) (any, error) {
		value, err := readText(token, 128, "token")
		if err != nil {
			return nil, err
		}
		m.recovery.DiscardPreview(value)
		return nil, nil
	})
}

type localRestoreResult struct {
	RestartRequired bool   `json:"restartRequired"`
	ErrorCode       string `json:"errorCode,omitempty"`
}

//export nestsaldo_local_confirm_restore
func nestsaldo_local_confirm_restore(handle C.uint64_t, token, confirmation C.nestsaldo_text, acknowledged, chrome, format C.uint8_t, out *C.nestsaldo_buffer) C.int32_t {
	return localRecoveryOperation(handle, out, func(m *managementSession) (any, error) {
		value, err := readText(token, 128, "token")
		if err != nil {
			return nil, err
		}
		text := ""
		if confirmation.length != 0 {
			text, err = readText(confirmation, 256, "confirmation")
			if err != nil {
				return nil, err
			}
		}
		if acknowledged > 1 || chrome > 1 || format > 1 {
			return nil, failure("validation", "confirmation", "expected boolean restore options")
		}
		return m.confirmLocalBackup(context.Background(), application.RestoreConfirmInput{
			Token: value, Confirmation: text, Acknowledged: acknowledged == 1, RestoreChrome: chrome == 1, RestoreFormat: format == 1,
		})
	})
}

func (m *managementSession) confirmLocalBackup(ctx context.Context, input application.RestoreConfirmInput) (localRestoreResult, error) {
	if m.app == nil {
		if err := m.requireEmptyLedger(ctx); err != nil {
			m.recovery.DiscardPreview(input.Token)
			return localRestoreResult{}, err
		}
	}
	result, err := m.recovery.ConfirmRestore(ctx, input)
	if !result.RestartRequired {
		return localRestoreResult{}, err
	}
	m.restartRequired = true
	reply := localRestoreResult{RestartRequired: true}
	if err != nil {
		var wire *apierror.WireError
		if errors.As(apierror.Wrap(err), &wire) {
			reply.ErrorCode = wire.Code
		} else {
			reply.ErrorCode = "internal"
		}
	}
	return reply, nil
}

//export nestsaldo_local_rebuild
func nestsaldo_local_rebuild(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return localOperation(handle, out, func(m *managementSession) (any, error) {
		return data.NewService(m.app, m.store, nil, nil).RebuildDerivedData(context.Background())
	})
}
