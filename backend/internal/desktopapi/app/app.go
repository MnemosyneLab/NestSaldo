// Package app exposes application identity and startup status.
package app

import (
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/version"
)

type Service struct {
	// startupErr records a database-open failure for the startup status.
	startupErr error
	found      int
	supported  int
	hasSchema  bool
	language   settings.Language
}

func NewService(startupErr error, language settings.Language) *Service {
	return &Service{startupErr: startupErr, language: language}
}

// NewServiceWithSchema reports a blocked startup together with the schema
// versions that are safe to show in the UI. It never includes a filesystem path.
func NewServiceWithSchema(startupErr error, found, supported int, language settings.Language) *Service {
	return &Service{startupErr: startupErr, found: found, supported: supported, hasSchema: true, language: language}
}

// AppInfoDTO mirrors internal/version's package-level identity constants.
type AppInfoDTO struct {
	Name        string `json:"name"`
	AppID       string `json:"appId"`
	Description string `json:"description"`
	Version     string `json:"version"`
	Build       string `json:"build"`
}

func (s *Service) AppInfo() AppInfoDTO {
	return AppInfoDTO{Name: version.Name, AppID: version.AppID, Description: version.Description, Version: version.Version, Build: version.Build}
}

// StartupDTO is the blocked-startup contract.
// Available is a successful DTO either way so the frontend can render the
// blocked page without calling any other service — those stay unregistered
// when the database could not be opened.
type StartupDTO struct {
	Language               settings.Language `json:"language"`
	Available              bool              `json:"available"`
	Code                   string            `json:"code,omitempty"`
	Field                  string            `json:"field,omitempty"`
	Message                string            `json:"message,omitempty"`
	FoundSchemaVersion     *int              `json:"foundSchemaVersion,omitempty"`
	SupportedSchemaVersion *int              `json:"supportedSchemaVersion,omitempty"`
}

func (s *Service) Startup() StartupDTO {
	if s == nil {
		return StartupDTO{Available: true, Language: settings.LanguageEnglish}
	}
	dto := StartupDTO{Available: s.startupErr == nil, Language: s.language}
	if dto.Available {
		return dto
	}
	wrapped := apierror.Wrap(s.startupErr)
	wire, ok := wrapped.(*apierror.WireError)
	if !ok || wire == nil {
		dto.Code = "internal"
		dto.Message = "an unexpected error occurred"
	} else {
		dto.Code = wire.Code
		dto.Field = wire.Field
		dto.Message = wire.Message
	}
	if s.hasSchema {
		found := s.found
		supported := s.supported
		dto.FoundSchemaVersion = &found
		dto.SupportedSchemaVersion = &supported
	}
	return dto
}
