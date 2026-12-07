package appports

import (
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/backup"
)

// Wire attaches production infrastructure adapters to the application
// composition root. cmd/nestsaldo and tests call this; application itself
// does not import infrastructure packages.
func Wire(service *application.Service) {
	if service == nil {
		return
	}
	service.SetBackup(backup.NewRuntime())
}
