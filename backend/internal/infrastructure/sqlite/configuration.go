package sqlite

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

// ConfigurationRepository shares the live DB connection, including backup and
// restore lifecycle. Values contain credentials and must never be logged/exported.
type ConfigurationRepository struct{ database *DB }

func NewConfigurationRepository(db *DB) *ConfigurationRepository { return &ConfigurationRepository{db} }
func (r *ConfigurationRepository) LoadConfiguration(key string) ([]byte, bool, error) {
	if r.database == nil || r.database.SQL == nil {
		return nil, false, sql.ErrConnDone
	}
	var data []byte
	err := r.database.SQL.QueryRow("SELECT value FROM app_configuration WHERE key = ?", key).Scan(&data)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, nil
	}
	return data, err == nil, err
}
func isFoldableMCPConfigKey(key string) bool {
	return key == settings.MCPConnectionKey ||
		strings.HasPrefix(key, settings.MCPOperationKeyPrefix) ||
		strings.HasPrefix(key, settings.MCPPlanKeyPrefix)
}

func (r *ConfigurationRepository) SaveConfiguration(key string, value []byte) error {
	if r.database == nil || r.database.SQL == nil {
		return sql.ErrConnDone
	}
	const upsert = "INSERT INTO app_configuration(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value"
	if key != settings.DurableSettingsKey && !isFoldableMCPConfigKey(key) {
		_, err := r.database.SQL.Exec(upsert, key, string(value))
		return err
	}
	ctx := context.Background()
	var shouldFold func(tx *sql.Tx) (bool, error)
	if key == settings.DurableSettingsKey {
		// An opt-in or credential edit must not turn every saved period stale or
		// obscure a pending backfill. Only fold exact non-valuation deltas.
		shouldFold = func(tx *sql.Tx) (bool, error) {
			var prior []byte
			err := tx.QueryRowContext(ctx, "SELECT value FROM app_configuration WHERE key=?", key).Scan(&prior)
			if errors.Is(err, sql.ErrNoRows) {
				return false, nil
			}
			if err != nil {
				return false, err
			}
			return settings.OnlyNonFinancialSettingsChanged(prior, value), nil
		}
	}
	return r.database.withFoldedReportAnchor(ctx, shouldFold, func(tx *sql.Tx) (bool, error) {
		var prior []byte
		err := tx.QueryRowContext(ctx, "SELECT value FROM app_configuration WHERE key=?", key).Scan(&prior)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return false, err
		}
		if err == nil && bytes.Equal(prior, value) {
			return false, nil
		}
		if _, err := tx.ExecContext(ctx, upsert, key, string(value)); err != nil {
			return false, err
		}
		return true, nil
	})
}
func (r *ConfigurationRepository) DeleteConfiguration(key string) error {
	if r.database == nil || r.database.SQL == nil {
		return sql.ErrConnDone
	}
	if !isFoldableMCPConfigKey(key) {
		_, err := r.database.SQL.Exec("DELETE FROM app_configuration WHERE key = ?", key)
		return err
	}
	ctx := context.Background()
	return r.database.withFoldedReportAnchor(ctx, nil, func(tx *sql.Tx) (bool, error) {
		res, err := tx.ExecContext(ctx, "DELETE FROM app_configuration WHERE key = ?", key)
		if err != nil {
			return false, err
		}
		n, err := res.RowsAffected()
		if err != nil {
			return false, err
		}
		return n > 0, nil
	})
}

// PruneMCPState removes expired MCP preview plans (past a 1-hour grace window)
// and completed receipts older than seven days outside the newest set.
// It preserves pending/unknown receipts and folds the report anchor.
func (r *ConfigurationRepository) PruneMCPState(now time.Time, keepNewest int) (int64, error) {
	if r.database == nil || r.database.SQL == nil {
		return 0, sql.ErrConnDone
	}
	if keepNewest < 20 {
		keepNewest = 20
	}
	ctx := context.Background()
	planCutoff := now.UTC().Add(-time.Hour)
	receiptCutoff := now.Add(-7 * 24 * time.Hour)
	var totalDeleted int64
	err := r.database.withFoldedReportAnchorCount(ctx, nil, func(tx *sql.Tx) (int64, error) {
		var keysToDelete []string
		planRows, err := tx.QueryContext(ctx, `
			SELECT key, coalesce(value->>'$.expiresAt', value->>'$.plan.expiresAt', '')
			FROM app_configuration
			WHERE key GLOB 'mcp.plan.*'`)
		if err != nil {
			return 0, err
		}
		for planRows.Next() {
			var key, expiresRaw string
			if err := planRows.Scan(&key, &expiresRaw); err != nil {
				_ = planRows.Close()
				return 0, err
			}
			expiresAt, parseErr := time.Parse(time.RFC3339Nano, expiresRaw)
			if parseErr != nil {
				expiresAt, parseErr = time.Parse(time.RFC3339, expiresRaw)
			}
			if parseErr == nil && !expiresAt.IsZero() && expiresAt.Before(planCutoff) {
				keysToDelete = append(keysToDelete, key)
			}
		}
		if err := planRows.Err(); err != nil {
			_ = planRows.Close()
			return 0, err
		}
		if err := planRows.Close(); err != nil {
			return 0, err
		}

		opRows, err := tx.QueryContext(ctx, `
			SELECT key, coalesce(value->>'$.createdAt', '') AS created_at
			FROM app_configuration
			WHERE key GLOB 'mcp.operation.*'
			  AND coalesce(value->>'$.status', '') IN ('succeeded', 'failed')
			ORDER BY rtrim(created_at, 'Z') DESC, key DESC
			LIMIT -1 OFFSET ?`, keepNewest)
		if err != nil {
			return 0, err
		}
		for opRows.Next() {
			var key, createdRaw string
			if err := opRows.Scan(&key, &createdRaw); err != nil {
				_ = opRows.Close()
				return 0, err
			}
			created, err := time.Parse(time.RFC3339Nano, createdRaw)
			if err == nil && created.Before(receiptCutoff) {
				keysToDelete = append(keysToDelete, key)
			}
		}
		if err := opRows.Err(); err != nil {
			_ = opRows.Close()
			return 0, err
		}
		if err := opRows.Close(); err != nil {
			return 0, err
		}
		if len(keysToDelete) == 0 {
			return 0, nil
		}
		var deleted int64
		const chunkSize = 200
		for start := 0; start < len(keysToDelete); start += chunkSize {
			end := min(start+chunkSize, len(keysToDelete))
			chunk := keysToDelete[start:end]
			placeholders := strings.Repeat("?,", len(chunk)-1) + "?"
			args := make([]any, len(chunk))
			for i, k := range chunk {
				args[i] = k
			}
			res, err := tx.ExecContext(ctx, "DELETE FROM app_configuration WHERE key IN ("+placeholders+")", args...)
			if err != nil {
				return 0, err
			}
			n, err := res.RowsAffected()
			if err != nil {
				return 0, err
			}
			deleted += n
		}
		totalDeleted = deleted
		return deleted, nil
	})
	return totalDeleted, err
}

// RecentOperationSummaries reads receipt metadata in one query. Timestamps
// are written in UTC RFC3339Nano, which omits trailing fractional zeros.
func (r *ConfigurationRepository) RecentOperationSummaries(limit int) ([]settings.MCPOperationSummary, error) {
	if r.database == nil || r.database.SQL == nil {
		return nil, sql.ErrConnDone
	}
	rows, err := r.database.SQL.Query(`
		SELECT coalesce(value->>'$.id',''), coalesce(value->>'$.tool',''),
		       coalesce(value->>'$.status',''), coalesce(value->>'$.createdAt','')
		FROM app_configuration WHERE key GLOB 'mcp.operation.*'
		ORDER BY rtrim(value->>'$.createdAt', 'Z') DESC, key DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := make([]settings.MCPOperationSummary, 0)
	for rows.Next() {
		var item settings.MCPOperationSummary
		if err := rows.Scan(&item.ID, &item.Tool, &item.Status, &item.CreatedAt); err != nil {
			return nil, err
		}
		if item.Status == "pending" {
			item.Status = "unknown"
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

func (r *ConfigurationRepository) CoreSettings() (string, string, error) {
	if r.database == nil || r.database.SQL == nil {
		return "", "", sql.ErrConnDone
	}
	var currency, timezone string
	err := r.database.SQL.QueryRow("SELECT base_currency FROM households LIMIT 1").Scan(&currency)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return "", "", err
	}
	if currency == "" {
		return "", "", nil
	}
	err = r.database.SQL.QueryRow("SELECT timezone FROM history_origins LIMIT 1").Scan(&timezone)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
	}
	if err != nil {
		return "", "", err
	}
	return currency, timezone, nil
}
