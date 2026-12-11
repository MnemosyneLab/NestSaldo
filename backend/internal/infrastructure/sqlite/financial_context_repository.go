package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// These are admission budgets, not truncation limits. Check each query inside
// the read transaction before allocating rows or decoding persisted JSON.
const contextInputRows = 100000
const contextInputBytes = 32 << 20

type contextBudgetQuery struct {
	tx          *sql.Tx
	rows, bytes int
	err         error
}

func (q *contextBudgetQuery) check(ctx context.Context, statement string, args ...any) error {
	if q.err != nil {
		return q.err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	probe, err := q.tx.QueryContext(ctx, "SELECT * FROM ("+statement+") LIMIT 0", args...)
	if err != nil {
		return err
	}
	columns, err := probe.Columns()
	probe.Close()
	if err != nil {
		return err
	}
	lengths := make([]string, len(columns))
	for i, col := range columns {
		lengths[i] = `COALESCE(length(CAST("` + strings.ReplaceAll(col, `"`, `""`) + `" AS BLOB)),0)`
	}
	bounded := fmt.Sprintf("SELECT * FROM (%s) LIMIT %d", statement, q.rows+1)
	var count, size int
	err = q.tx.QueryRowContext(ctx, "SELECT COUNT(*), COALESCE(SUM("+strings.Join(lengths, "+")+"),0) FROM ("+bounded+")", args...).Scan(&count, &size)
	if err != nil {
		return err
	}
	// Include per-row decoding/object overhead in the byte admission budget.
	size += count * 256
	if count > q.rows || size > q.bytes {
		q.err = &domain.Error{Code: domain.ErrorCode("too_large"), Message: "financial context inputs exceed the bounded read budget"}
		return q.err
	}
	q.rows -= count
	q.bytes -= size
	return nil
}
func (q *contextBudgetQuery) QueryContext(ctx context.Context, statement string, args ...any) (*sql.Rows, error) {
	if err := q.check(ctx, statement, args...); err != nil {
		return nil, err
	}
	return q.tx.QueryContext(ctx, statement, args...)
}
func (q *contextBudgetQuery) QueryRowContext(ctx context.Context, statement string, args ...any) *sql.Row {
	if err := q.check(ctx, statement, args...); err != nil {
		q.err = err
		cancelled, cancel := context.WithCancel(ctx)
		cancel()
		return q.tx.QueryRowContext(cancelled, statement, args...)
	}
	return q.tx.QueryRowContext(ctx, statement, args...)
}

func (r *Repository) ReadFinancialContextInputs(ctx context.Context, historical bool, ids []domain.AccountID, now time.Time) (domain.FinancialContextInputs, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return domain.FinancialContextInputs{}, err
	}
	defer tx.Rollback()
	q := &contextBudgetQuery{tx: tx, rows: contextInputRows, bytes: contextInputBytes}
	portfolio, err := readPortfolioSnapshotQuery(ctx, q, domain.AccountFilter{IncludeArchived: true})
	if q.err != nil {
		return domain.FinancialContextInputs{}, q.err
	}
	if err != nil {
		return domain.FinancialContextInputs{}, err
	}
	if portfolio.Household == nil {
		return domain.FinancialContextInputs{}, &domain.Error{Code: domain.ErrorCode("household_required"), Message: "household is required"}
	}
	for _, id := range ids {
		found := false
		for _, a := range portfolio.Accounts {
			if a.Account.ID == id {
				found = true
				break
			}
		}
		if !found {
			return domain.FinancialContextInputs{}, &domain.Error{Code: domain.ErrNotFound, Message: "selected account was not found"}
		}
	}
	result := domain.FinancialContextInputs{Portfolio: portfolio}
	if historical {
		if portfolio.Origin == nil {
			return result, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
		}
		// Full dependencies are deliberately retained, including transfer endpoints.
		batch, loadErr := loadHistoricalSnapshotBatchQuery(ctx, q, portfolio.Household.ID, now)
		if q.err != nil {
			return result, q.err
		}
		if loadErr != nil {
			return result, loadErr
		}
		result.History = &batch
	}
	if err := tx.Commit(); err != nil {
		return result, err
	}
	return result, nil
}

func financialHistoryOrigin(ctx context.Context, q queryer, ids []domain.AccountID) (domain.HistoryOrigin, error) {
	var id string
	if err := q.QueryRowContext(ctx, `SELECT id FROM households WHERE singleton_key=1`).Scan(&id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return domain.HistoryOrigin{}, &domain.Error{Code: domain.ErrorCode("household_required"), Message: "household is required"}
		}
		return domain.HistoryOrigin{}, err
	}
	household, err := domain.ParseHouseholdID(id)
	if err != nil {
		return domain.HistoryOrigin{}, err
	}
	if len(ids) > 0 {
		values := make([]string, len(ids))
		for i, id := range ids {
			values[i] = id.String()
		}
		marks, args := sqlInArgs(values)
		var count int
		if err := q.QueryRowContext(ctx, `SELECT count(*) FROM accounts WHERE household_id=? AND id IN (`+marks+`)`, append([]any{household.String()}, args...)...).Scan(&count); err != nil {
			return domain.HistoryOrigin{}, err
		}
		if count != len(ids) {
			return domain.HistoryOrigin{}, &domain.Error{Code: domain.ErrNotFound, Message: "selected account was not found"}
		}
	}
	origin, err := historyOriginQuery(ctx, q, household)
	if err != nil {
		return domain.HistoryOrigin{}, err
	}
	if origin == nil {
		return domain.HistoryOrigin{}, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
	}
	return *origin, nil
}

func (r *Repository) ReadFinancialHistoryOrigin(ctx context.Context, ids []domain.AccountID) (domain.HistoryOrigin, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return domain.HistoryOrigin{}, err
	}
	defer tx.Rollback()
	origin, err := financialHistoryOrigin(ctx, tx, ids)
	if err != nil {
		return domain.HistoryOrigin{}, err
	}
	return origin, tx.Commit()
}

func (r *Repository) ReadFinancialHistoryInputs(ctx context.Context, ids []domain.AccountID, plan func(domain.HistoryOrigin) (domain.FinancialHistoryRead, error)) (result domain.FinancialContextInputs, err error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return result, err
	}
	defer tx.Rollback()
	origin, err := financialHistoryOrigin(ctx, tx, ids)
	if err != nil {
		return result, err
	}
	read, err := plan(origin)
	if err != nil {
		return result, err
	}
	// The financial-context package has its own cumulative admission budget.
	// Wealth History keeps the bounded-read policy of its existing entry point.
	var q queryer = tx
	if read.EnforceContextBudget {
		budget := &contextBudgetQuery{tx: tx, rows: contextInputRows, bytes: contextInputBytes}
		q = budget
		defer func() {
			if budget.err != nil {
				err = budget.err
			}
		}()
	}
	var portfolio domain.PortfolioSnapshot
	if read.IncludeCurrent {
		portfolio, err = readPortfolioSnapshotQuery(ctx, q, domain.AccountFilter{IncludeArchived: true})
	} else {
		portfolio, err = readHistoricalSeriesPortfolio(ctx, q, origin.HouseholdID)
		if err == nil {
			portfolio.FXPreferences, err = listFXPreferencesQuery(ctx, q, origin.HouseholdID)
		}
	}
	if err != nil {
		return result, err
	}
	result.Portfolio = portfolio
	batch, err := loadHistoricalSnapshotFacts(ctx, q, origin, portfolio, read.ActivityThrough, false, true, false, false, nil, true)
	if err != nil {
		return result, err
	}
	result.History = &batch
	// Snapshot completeness is a household property even for a scoped report.
	// Keep all relevant historical prices for its replay, but scope stored items.
	priceScope := ids
	if read.VerifySnapshots {
		priceScope = nil
	}
	batch.InstrumentQuoteFacts, batch.FXQuoteFacts, err = loadFinancialHistoryQuotes(ctx, q, portfolio, priceScope, read)
	if err != nil {
		return result, err
	}
	if read.VerifySnapshots {
		start, _ := time.Parse(time.DateOnly, read.FirstDate)
		end, _ := time.Parse(time.DateOnly, read.LastDate)
		var account domain.AccountID
		var known map[domain.AccountID]bool
		if len(ids) == 1 {
			account = ids[0]
			known = make(map[domain.AccountID]bool, len(portfolio.Accounts))
			for _, record := range portfolio.Accounts {
				known[record.Account.ID] = true
			}
		}
		result.Snapshots, err = listDailyValuationSnapshotsForAccountQuery(ctx, q, origin.HouseholdID, start, end, account, known)
		if err != nil {
			return result, err
		}
		if read.PlanAnalysisQuotes != nil {
			result.AnalysisPrices, result.AnalysisRates, err = loadFinancialAnalysisQuoteEvidence(ctx, q, batch, read.PlanAnalysisQuotes(result))
			if err != nil {
				return result, err
			}
			result.HasAnalysisEvidence = true
		}
	}
	return result, tx.Commit()
}
