package data

import (
	"context"
	"os"
	"path/filepath"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/native"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
)

type Service struct {
	app     *application.Service
	store   *settings.Store
	dialogs native.Dialogs
	refresh native.RefreshGate
}

func NewService(app *application.Service, store *settings.Store, dialogs native.Dialogs, refresh native.RefreshGate) *Service {
	if dialogs == nil {
		dialogs = native.NoopDialogs{}
	}
	if refresh == nil {
		refresh = native.NoopRefresh{}
	}
	return &Service{app: app, store: store, dialogs: dialogs, refresh: refresh}
}

type BackupStatusDTO struct {
	Available          bool   `json:"available"`
	BackupFileName     string `json:"backupFileName,omitempty"`
	CreatedAt          string `json:"createdAt,omitempty"`
	SchemaVersion      int    `json:"schemaVersion,omitempty"`
	AppVersion         string `json:"appVersion,omitempty"`
	AppBuild           string `json:"appBuild,omitempty"`
	VerificationResult string `json:"verificationResult,omitempty"`
}

func (s *Service) LastBackupStatus() (BackupStatusDTO, error) {
	if s.app == nil {
		return BackupStatusDTO{}, nil
	}
	status, available, err := s.app.LastBackupStatus()
	if err != nil {
		return BackupStatusDTO{}, apierror.Wrap(err)
	}
	if !available {
		return BackupStatusDTO{}, nil
	}
	return BackupStatusDTO{
		Available: true, BackupFileName: status.BackupFileName, CreatedAt: status.CreatedAt,
		SchemaVersion: status.SchemaVersion, AppVersion: status.AppVersion, AppBuild: status.AppBuild,
		VerificationResult: status.VerificationResult,
	}, nil
}

type BackupResultDTO struct {
	Cancelled          bool   `json:"cancelled"`
	FileName           string `json:"fileName,omitempty"`
	CreatedAt          string `json:"createdAt,omitempty"`
	SchemaVersion      int    `json:"schemaVersion,omitempty"`
	AppVersion         string `json:"appVersion,omitempty"`
	AppBuild           string `json:"appBuild,omitempty"`
	Accounts           int    `json:"accounts"`
	Holdings           int    `json:"holdings"`
	Activities         int    `json:"activities"`
	VerificationResult string `json:"verificationResult,omitempty"`
}

func (s *Service) CreateBackup() (BackupResultDTO, error) {
	if s.app == nil {
		return BackupResultDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrUnavailable, Message: "database is not available"})
	}
	filename := s.app.DefaultBackupFileName()
	path, err := s.dialogs.SaveFile(native.BackupTitle, filename, native.BackupFilter, "*"+application.BackupFileExt)
	if err != nil {
		return BackupResultDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrUnavailable, Message: "the backup location could not be selected"})
	}
	if path == "" {
		return BackupResultDTO{Cancelled: true}, nil
	}
	if !strings.HasSuffix(strings.ToLower(path), application.BackupFileExt) {
		path += application.BackupFileExt
	}
	destination, statErr := os.Lstat(path)
	if statErr != nil && !os.IsNotExist(statErr) {
		return BackupResultDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrUnavailable, Message: "the backup destination could not be checked"})
	}
	if statErr == nil {
		replace, confirmErr := s.dialogs.ConfirmReplace(filepath.Base(path))
		if confirmErr != nil {
			return BackupResultDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrUnavailable, Message: "the existing backup could not be confirmed"})
		}
		if !replace {
			return BackupResultDTO{Cancelled: true}, nil
		}
	}
	return s.CreateAt(path, destination)
}

// CreateAt is called after the native picker and replacement confirmation.
// The writer rechecks the identity before publishing the verified package.
func (s *Service) CreateAt(path string, destination os.FileInfo) (BackupResultDTO, error) {
	if s.app == nil {
		return BackupResultDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrUnavailable, Message: "database is not available"})
	}
	settingsJSON := []byte("{}\n")
	if s.store != nil {
		if destination != nil {
			settingsFile, err := os.Stat(s.store.Path)
			if (err != nil && !os.IsNotExist(err)) || os.SameFile(settingsFile, destination) {
				return BackupResultDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrValidation, Field: "destination", Message: "choose a different backup file"})
			}
		}
		current, status, err := s.store.LoadWithStatus()
		if err != nil || status == settings.LoadStatusIncompatible || status == settings.LoadStatusRecovered {
			return BackupResultDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrUnavailable, Message: "backup preferences could not be read"})
		}
		encoded, err := settings.PresentationJSON(current)
		if err != nil {
			return BackupResultDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrUnavailable, Message: "backup preferences could not be encoded"})
		}
		settingsJSON = append(encoded, '\n')
	}
	s.refresh.CancelAllAndWait()
	result, err := s.app.CreateBackupReplacing(context.Background(), path, settingsJSON, destination)
	if err != nil {
		return BackupResultDTO{}, apierror.Wrap(err)
	}
	return BackupResultDTO{
		FileName: result.FileName, CreatedAt: result.CreatedAt, SchemaVersion: result.SchemaVersion,
		AppVersion: result.AppVersion, AppBuild: result.AppBuild, Accounts: result.Accounts,
		Holdings: result.Holdings, Activities: result.Activities, VerificationResult: result.VerificationResult,
	}, nil
}

// RebuildDerivedData preserves input facts and atomically replaces calculations.
func (s *Service) RebuildDerivedData(ctx context.Context) (application.DerivedDataRebuildResult, error) {
	if s.app == nil {
		return application.DerivedDataRebuildResult{}, apierror.Wrap(&domain.Error{Code: domain.ErrUnavailable, Message: "database is not available"})
	}
	s.refresh.CancelAllAndWait()
	result, err := s.app.RebuildDerivedData(ctx)
	return result, apierror.Wrap(err)
}
