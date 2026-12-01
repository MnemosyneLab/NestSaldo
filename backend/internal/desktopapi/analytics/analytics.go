// Package analytics exposes the current instrument holdings read model.
package analytics

import "github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"

type Service struct{ app *application.Service }

func NewService(app *application.Service) *Service { return &Service{app: app} }
