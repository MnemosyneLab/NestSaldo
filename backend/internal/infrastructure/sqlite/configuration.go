package sqlite

import (
	"context"
	"database/sql"
	"errors"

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
func (r *ConfigurationRepository) SaveConfiguration(key string, value []byte) error {
	if r.database == nil || r.database.SQL == nil {
		return sql.ErrConnDone
	}
	const upsert = "INSERT INTO app_configuration(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value"
	if key != settings.DurableSettingsKey {
		_, err := r.database.SQL.Exec(upsert, key, string(value))
		return err
	}
	ctx := context.Background()
	return r.database.WithTx(ctx, func(tx *sql.Tx) error {
		// An opt-in must not turn every saved period stale or obscure a
		// pending backfill. Only fold an exact scheduling-only delta.
		var prior []byte
		err := tx.QueryRowContext(ctx, `SELECT value FROM app_configuration
			WHERE key=? AND EXISTS (SELECT 1 FROM app_configuration WHERE key=?)`, key, reportAnchorKey).Scan(&prior)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		var state, saved reportAnchor
		if prior != nil && settings.OnlyReportAutomationChanged(prior, value) {
			state, saved, err = reportRevision(ctx, tx)
			if err != nil {
				return err
			}
			state, err = withReportImpact(ctx, tx, state, saved)
			if err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, upsert, key, string(value)); err != nil {
			return err
		}
		if saved.Physical != 0 {
			return advanceReportAnchor(ctx, tx, state)
		}
		return nil
	})
}
func (r *ConfigurationRepository) DeleteConfiguration(key string) error {
	if r.database == nil || r.database.SQL == nil {
		return sql.ErrConnDone
	}
	_, err := r.database.SQL.Exec("DELETE FROM app_configuration WHERE key = ?", key)
	return err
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
