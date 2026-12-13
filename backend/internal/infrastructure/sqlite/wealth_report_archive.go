package sqlite

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

// Use private, namespaced rows in the ledger just like product receipts. The
// entire archive participates in the same SQLite snapshot and restore, without
// changing the native schema or weakening the financial trigger contract.
const (
	reportPrefix    = "wealth.report.v1."
	reportAnchorKey = reportPrefix + "source"
	reportRetention = 3
)

// app_configuration is itself a tracked source. Only a verified, contiguous
// run of our own writes may be folded out of the report input revision. All
// other consumers keep seeing the real source journal, including these writes.
type reportAnchor struct {
	Source   domain.WealthReportSource `json:"source"`
	Physical int64                     `json:"physical"`
}

func reportSource(ctx context.Context, q queryer) (reportAnchor, error) {
	var state, saved reportAnchor
	var raw []byte
	err := q.QueryRowContext(ctx, `SELECT r.household_id, r.tracking_epoch, r.revision,
		(SELECT value FROM app_configuration WHERE key=?)
		FROM financial_source_revision r JOIN households h ON h.id=r.household_id
		WHERE h.singleton_key=1 AND r.tracking_version=?`, reportAnchorKey, financialTrackingVersion).
		Scan(&state.Source.HouseholdID, &state.Source.Epoch, &state.Physical, &raw)
	if errors.Is(err, sql.ErrNoRows) {
		return state, &domain.Error{Code: domain.ErrUnavailable, Field: "reportSource", Message: "report source is unavailable"}
	}
	if err != nil {
		return state, err
	}
	state.Source.Revision = state.Physical
	if raw != nil {
		if jsoncodec.Unmarshal(raw, &saved) != nil || saved.Source.Revision < 0 || saved.Source.Revision >= saved.Physical {
			return state, storedIntegrity("reportSource", "invalid report source checkpoint")
		}
		if saved.Source.HouseholdID == state.Source.HouseholdID && saved.Source.Epoch == state.Source.Epoch &&
			saved.Physical == state.Physical {
			state.Source.Revision = saved.Source.Revision
		}
	}
	return state, nil
}

func (r *Repository) WealthReportSource(ctx context.Context) (domain.WealthReportSource, error) {
	state, err := reportSource(ctx, r.database.SQL)
	return state.Source, err
}

// Keep the list index separate from the potentially large immutable bodies.
type reportIndex struct {
	Key     string          `json:"key"`
	History []reportVersion `json:"history"`
}

type reportVersion struct {
	Version       int                       `json:"version"`
	GeneratedAt   time.Time                 `json:"generatedAt"`
	GeneratedFrom domain.WealthReportSource `json:"generatedFrom"`
	VerifiedAt    time.Time                 `json:"verifiedAt"`
	VerifiedFrom  domain.WealthReportSource `json:"verifiedFrom"`
	Summary       []byte                    `json:"summary"`
	Digest        string                    `json:"digest"`
}

func reportIndexPrefix(id domain.HouseholdID) string {
	return reportPrefix + "index." + hex.EncodeToString([]byte(id)) + "."
}

func reportIndexKey(id domain.HouseholdID, key string) string {
	return reportIndexPrefix(id) + hex.EncodeToString([]byte(key))
}

func reportBodyKey(indexKey string, version int) string {
	return reportPrefix + "body." + strings.TrimPrefix(indexKey, reportPrefix+"index.") + "." + strconv.Itoa(version)
}

func reportDigest(summary, content []byte) string {
	h := sha256.New()
	h.Write(summary)
	h.Write([]byte{0}) // a literal NUL cannot occur in either valid JSON document
	h.Write(content)
	return hex.EncodeToString(h.Sum(nil))
}

func reportObject(data []byte) bool {
	return bytes.HasPrefix(bytes.TrimSpace(data), []byte("{")) && utf8.Valid(data) && jsoncodec.Valid(data)
}

func decodeReportIndex(id domain.HouseholdID, key string, raw []byte) (reportIndex, error) {
	var index reportIndex
	if jsoncodec.Unmarshal(raw, &index) != nil || index.Key == "" || key != reportIndexKey(id, index.Key) ||
		len(index.History) == 0 || len(index.History) > reportRetention {
		return index, storedIntegrity("report", "invalid report index")
	}
	for i, v := range index.History {
		if v.Version < 1 || v.Version != index.History[0].Version-i ||
			v.GeneratedFrom.HouseholdID != id || v.VerifiedFrom.HouseholdID != id ||
			v.GeneratedAt.IsZero() || v.VerifiedAt.IsZero() || !reportObject(v.Summary) || len(v.Digest) != sha256.Size*2 {
			return index, storedIntegrity("report", "invalid report version")
		}
	}
	return index, nil
}

func loadReportIndex(ctx context.Context, tx *sql.Tx, id domain.HouseholdID, key string) (reportIndex, error) {
	var raw []byte
	indexKey := reportIndexKey(id, key)
	err := tx.QueryRowContext(ctx, "SELECT value FROM app_configuration WHERE key=?", indexKey).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return reportIndex{Key: key}, nil
	}
	if err != nil {
		return reportIndex{}, err
	}
	return decodeReportIndex(id, indexKey, raw)
}

func (index reportIndex) record(source domain.WealthReportSource, v reportVersion) domain.WealthReportRecord {
	record := domain.WealthReportRecord{
		Key: index.Key, Version: v.Version, GeneratedAt: v.GeneratedAt, VerifiedAt: v.VerifiedAt,
		Summary: v.Summary, Stale: v.VerifiedFrom != source || v.Version != index.History[0].Version,
	}
	for _, item := range index.History {
		record.Versions = append(record.Versions, item.Version)
	}
	return record
}

func (r *Repository) ListWealthReports(ctx context.Context) ([]domain.WealthReportRecord, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	state, err := reportSource(ctx, tx)
	if err != nil {
		return nil, err
	}
	rows, err := tx.QueryContext(ctx, "SELECT key,value FROM app_configuration WHERE key GLOB ? ORDER BY key", reportIndexPrefix(state.Source.HouseholdID)+"*")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	records := []domain.WealthReportRecord{}
	for rows.Next() {
		var key string
		var raw []byte
		if err = rows.Scan(&key, &raw); err != nil {
			return nil, err
		}
		index, err := decodeReportIndex(state.Source.HouseholdID, key, raw)
		if err != nil {
			return nil, err
		}
		records = append(records, index.record(state.Source, index.History[0]))
	}
	return records, rows.Err()
}

func reportContent(ctx context.Context, tx *sql.Tx, indexKey string, v reportVersion) ([]byte, error) {
	var raw []byte
	err := tx.QueryRowContext(ctx, "SELECT value FROM app_configuration WHERE key=?", reportBodyKey(indexKey, v.Version)).Scan(&raw)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	if raw == nil || reportDigest(v.Summary, raw) != v.Digest || !reportObject(raw) {
		return nil, storedIntegrity("report", "report content failed verification")
	}
	return raw, nil
}

// Version zero selects the latest version within the same read snapshot.
func (r *Repository) ReadWealthReport(ctx context.Context, key string, version int) (domain.WealthReportRecord, error) {
	var record domain.WealthReportRecord
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return record, err
	}
	defer tx.Rollback()
	state, err := reportSource(ctx, tx)
	if err != nil {
		return record, err
	}
	index, err := loadReportIndex(ctx, tx, state.Source.HouseholdID, key)
	if err != nil {
		return record, err
	}
	for _, v := range index.History {
		if version == 0 || version == v.Version {
			record = index.record(state.Source, v)
			record.Content, err = reportContent(ctx, tx, reportIndexKey(state.Source.HouseholdID, key), v)
			return record, err
		}
	}
	return record, &domain.Error{Code: domain.ErrNotFound, Field: "report", Message: "report version not found"}
}

func saveReportMetadata(ctx context.Context, tx *sql.Tx, key string, value any) error {
	raw, err := jsoncodec.Marshal(value)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO app_configuration(key,value) VALUES(?,?)
		ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, string(raw))
	return err
}

func (r *Repository) PublishWealthReport(ctx context.Context, c domain.WealthReportCandidate) (domain.WealthReportRecord, error) {
	var result domain.WealthReportRecord
	if strings.TrimSpace(c.Key) == "" || !utf8.ValidString(c.Key) || c.GeneratedAt.IsZero() || !reportObject(c.Summary) || !reportObject(c.Content) {
		return result, &domain.Error{Code: domain.ErrValidation, Field: "report", Message: "invalid report candidate"}
	}
	digest := reportDigest(c.Summary, c.Content)
	indexKey := reportIndexKey(c.Source.HouseholdID, c.Key)
	err := r.database.WithTx(ctx, func(tx *sql.Tx) error {
		state, err := reportSource(ctx, tx)
		if err != nil {
			return err
		}
		if c.Source != state.Source {
			return &domain.Error{Code: domain.ErrConflict, Field: "reportSource", Message: "ledger changed during report generation"}
		}
		index, err := loadReportIndex(ctx, tx, c.Source.HouseholdID, c.Key)
		if err != nil {
			return err
		}
		var previous reportVersion
		if len(index.History) > 0 {
			previous = index.History[0]
			if _, err = reportContent(ctx, tx, indexKey, previous); err != nil {
				return err
			}
		}
		changed := previous.Digest != digest
		at := c.GeneratedAt.UTC()
		if changed {
			v := reportVersion{Version: previous.Version + 1, GeneratedAt: at, GeneratedFrom: c.Source, Summary: c.Summary, Digest: digest}
			if _, err = tx.ExecContext(ctx, "INSERT INTO app_configuration(key,value) VALUES(?,?)", reportBodyKey(indexKey, v.Version), string(c.Content)); err != nil {
				return err
			}
			state.Physical++
			index.History = append([]reportVersion{v}, index.History...)
			if len(index.History) > reportRetention {
				last := index.History[reportRetention]
				if _, err = tx.ExecContext(ctx, "DELETE FROM app_configuration WHERE key=?", reportBodyKey(indexKey, last.Version)); err != nil {
					return err
				}
				state.Physical++
				index.History = index.History[:reportRetention]
			}
		}
		index.History[0].VerifiedFrom = c.Source
		index.History[0].VerifiedAt = at
		result = index.record(c.Source, index.History[0])
		result.Content = c.Content
		result.Changed = changed
		if !changed && previous.VerifiedFrom == c.Source && previous.VerifiedAt.Equal(at) {
			return nil
		}
		if err = saveReportMetadata(ctx, tx, indexKey, index); err != nil {
			return err
		}
		// One source increment for the updated index and one for the anchor.
		// Refuse to mask concurrent or unexpected writes, missing triggers, or
		// a changed trigger contract. The whole publication rolls back on error.
		state.Physical += 2
		if err = saveReportMetadata(ctx, tx, reportAnchorKey, state); err != nil {
			return err
		}
		actual, err := reportSource(ctx, tx)
		if err != nil {
			return err
		}
		if actual != state {
			return storedIntegrity("reportSource", "unexpected revision during report publication")
		}
		return nil
	})
	if err != nil {
		return domain.WealthReportRecord{}, err
	}
	return result, nil
}
