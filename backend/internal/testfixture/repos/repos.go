// Package repos registers the already-open synthetic database's real
// transaction boundary with the isolated fixture writer.
package repos

import (
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture/storage"
)

func New(db *sqlite.DB) *sqlite.Repository {
	r := sqlite.NewRepository(db)
	storage.Register(db.Path, storage.Handle{SQL: db.SQL, WithTx: db.WithTx})
	return r
}
