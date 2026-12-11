package application

import (
	"context"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"time"
)

// FinancialContextRepository loads and validates scope in the same bounded,
// read-only transaction as its inputs. Historical inputs retain both sides of
// transfers; scope projection happens only after replay.
type FinancialContextRepository interface {
	ReadFinancialContextInputs(context.Context, bool, []domain.AccountID, time.Time) (FinancialContextInputs, error)
}
type FinancialContextInputs = domain.FinancialContextInputs

// The optimized reader validates dates against the origin read in the same
// transaction. Preflight is also available separately before snapshot writes.
type financialHistoryRepository interface {
	ReadFinancialHistoryOrigin(context.Context, []domain.AccountID) (domain.HistoryOrigin, error)
	ReadFinancialHistoryInputs(context.Context, []domain.AccountID, func(domain.HistoryOrigin) (domain.FinancialHistoryRead, error)) (FinancialContextInputs, error)
}
