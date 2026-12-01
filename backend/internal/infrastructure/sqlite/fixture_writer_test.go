package sqlite

import "github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture/storage"

func fixtureWriter(repo *Repository) *storage.Writer {
	return storage.NewWriter(storage.Handle{SQL: repo.database.SQL, WithTx: repo.database.WithTx})
}
