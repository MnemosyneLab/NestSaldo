package sqlite

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"slices"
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

// app_configuration is itself a tracked source. Only verified, contiguous
// archive, scheduling or reconciliation preview writes are folded out of the report
// input revision. All other consumers keep seeing the real source journal.
type reportAnchor struct {
	Source     domain.WealthReportSource `json:"source"`
	Physical   int64                     `json:"physical"`
	Generation int64                     `json:"generation"`
	Resolver   string                    `json:"resolver"`
	Changes    []reportImpact            `json:"changes,omitempty"`
}

// Revision capture and publication always use the full source token. The
// narrower impact analysis is only for displaying previously saved reports.
func reportRevision(ctx context.Context, q queryer) (state, saved reportAnchor, err error) {
	var raw []byte
	err = q.QueryRowContext(ctx, `SELECT r.household_id, r.tracking_epoch, r.revision,
		COALESCE(s.input_generation,0), COALESCE(s.resolver_policy_version,''),
		(SELECT value FROM app_configuration WHERE key=?)
		FROM financial_source_revision r JOIN households h ON h.id=r.household_id
		LEFT JOIN history_snapshot_state s ON s.household_id=r.household_id
		WHERE h.singleton_key=1 AND r.tracking_version=?`, reportAnchorKey, financialTrackingVersion).
		Scan(&state.Source.HouseholdID, &state.Source.Epoch, &state.Physical, &state.Generation, &state.Resolver, &raw)
	if errors.Is(err, sql.ErrNoRows) {
		err = &domain.Error{Code: domain.ErrUnavailable, Field: "reportSource", Message: "report source is unavailable"}
	}
	if err != nil {
		return
	}
	state.Source.Revision = state.Physical
	if raw == nil {
		return
	}
	if jsoncodec.Unmarshal(raw, &saved) != nil || saved.Source.Revision < 0 || saved.Source.Revision >= saved.Physical {
		return state, saved, storedIntegrity("reportSource", "invalid report source checkpoint")
	}
	if saved.Source.HouseholdID != state.Source.HouseholdID || saved.Source.Epoch != state.Source.Epoch {
		return state, reportAnchor{}, nil
	}
	if !validReportImpacts(saved) {
		// A damaged date index cannot establish that an earlier report is
		// still valid. Retain the full revision guard and drop its dates.
		saved.Changes = nil
	}
	if saved.Physical == state.Physical {
		state.Source.Revision = saved.Source.Revision
		state.Changes = saved.Changes
	}
	return
}

func reportSource(ctx context.Context, tx *sql.Tx) (reportAnchor, error) {
	state, saved, err := reportRevision(ctx, tx)
	if err != nil {
		return state, err
	}
	return withReportImpact(ctx, tx, state, saved)
}

func withReportImpact(ctx context.Context, tx *sql.Tx, state, saved reportAnchor) (reportAnchor, error) {
	if saved.Physical == 0 || saved.Physical >= state.Physical {
		return state, nil
	}
	impact, err := readReportImpact(ctx, tx, saved, state)
	if err != nil {
		return state, err
	}
	// Absence of a proven date discards the earlier chain. Only reports
	// verified at or after this new checkpoint can benefit from future dates.
	if impact.Days != (domain.WealthReportImpact{}) {
		state.Changes = appendReportImpact(saved.Changes, impact)
	}
	return state, nil
}

func (r *Repository) WealthReportSource(ctx context.Context) (domain.WealthReportSource, error) {
	state, _, err := reportRevision(ctx, r.database.SQL)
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

func (index reportIndex) record(state reportAnchor, v reportVersion) domain.WealthReportRecord {
	record := domain.WealthReportRecord{
		Key: index.Key, Version: v.Version, GeneratedAt: v.GeneratedAt, VerifiedAt: v.VerifiedAt,
		Summary: v.Summary,
	}
	if v.Version != index.History[0].Version {
		record.Stale = true
	} else if v.VerifiedFrom != state.Source {
		record.Stale = true
		record.Impact = state.impactSince(v.VerifiedFrom)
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
	records := []domain.WealthReportRecord{}
	err = visitReportIndexes(ctx, tx, state.Source.HouseholdID, reportIndexPrefix(state.Source.HouseholdID), func(index reportIndex) {
		records = append(records, index.record(state, index.History[0]))
	})
	if err != nil {
		return nil, err
	}
	return records, nil
}

// WealthReportIndexes loads only the requested calendar window in batched IN
// queries, without scanning the household archive or decoding any version bodies.
func (r *Repository) WealthReportIndexes(ctx context.Context, keys []string) (map[string]domain.WealthReportRecord, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	state, err := reportSource(ctx, tx)
	if err != nil {
		return nil, err
	}
	records := make(map[string]domain.WealthReportRecord, len(keys))
	if len(keys) == 0 {
		return records, nil
	}
	indexKeys := make([]string, 0, len(keys))
	seen := make(map[string]struct{}, len(keys))
	for _, key := range keys {
		indexKey := reportIndexKey(state.Source.HouseholdID, key)
		if _, dup := seen[indexKey]; dup {
			continue
		}
		seen[indexKey] = struct{}{}
		indexKeys = append(indexKeys, indexKey)
	}
	const chunkSize = 500
	for start := 0; start < len(indexKeys); start += chunkSize {
		end := min(start+chunkSize, len(indexKeys))
		marks, args := sqlInArgs(indexKeys[start:end])
		rows, err := tx.QueryContext(ctx, "SELECT key,value FROM app_configuration WHERE key IN ("+marks+")", args...)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var indexKey string
			var raw []byte
			if err := rows.Scan(&indexKey, &raw); err != nil {
				rows.Close()
				return nil, err
			}
			index, err := decodeReportIndex(state.Source.HouseholdID, indexKey, raw)
			if err != nil {
				rows.Close()
				return nil, err
			}
			if len(index.History) > 0 {
				records[index.Key] = index.record(state, index.History[0])
			}
		}
		if err := rows.Err(); err != nil {
			rows.Close()
			return nil, err
		}
		rows.Close()
	}
	return records, nil
}

func visitReportIndexes(ctx context.Context, tx *sql.Tx, id domain.HouseholdID, prefix string, visit func(reportIndex)) error {
	rows, err := tx.QueryContext(ctx, "SELECT key,value FROM app_configuration WHERE key GLOB ? ORDER BY key", prefix+"*")
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var key string
		var raw []byte
		if err := rows.Scan(&key, &raw); err != nil {
			return err
		}
		index, err := decodeReportIndex(id, key, raw)
		if err != nil {
			return err
		}
		visit(index)
	}
	return rows.Err()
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

// VerifyWealthReportArchive checks a backup snapshot before it can replace a
// backup or a ledger. Keep the full body scan off normal opens and list reads.
// A restore can rotate the tracking epoch, so historical revisions need not
// match the live ledger's current revision.
func (db *DB) VerifyWealthReportArchive(ctx context.Context) error {
	tx, err := db.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var total, anchors int
	if err := tx.QueryRowContext(ctx, `SELECT count(*), count(*) FILTER (WHERE key=?)
		FROM app_configuration WHERE key GLOB ?`, reportAnchorKey, reportPrefix+"*").Scan(&total, &anchors); err != nil || total == 0 {
		return err
	}
	if anchors != 1 {
		return storedIntegrity("reportSource", "missing report source checkpoint")
	}
	state, _, err := reportRevision(ctx, tx)
	if err != nil {
		return err
	}
	var indexes []reportIndex
	err = visitReportIndexes(ctx, tx, state.Source.HouseholdID, reportPrefix+"index.", func(index reportIndex) {
		indexes = append(indexes, index)
	})
	if err != nil {
		return err
	}
	// The index cursor is exhausted. Read at most one large body at a time.
	expected := anchors + len(indexes)
	for _, index := range indexes {
		key := reportIndexKey(state.Source.HouseholdID, index.Key)
		for _, version := range index.History {
			if _, err := reportContent(ctx, tx, key, version); err != nil {
				return err
			}
			expected++
		}
	}
	if expected != total || len(indexes) == 0 {
		return storedIntegrity("report", "unexpected report archive entries")
	}
	return nil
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
			record = index.record(state, v)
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

// Account for mutatedRows metadata writes plus this checkpoint row.
// Unexpected writes or a broken trigger contract must roll back all rows
// rather than mask a financial change.
func advanceReportAnchorBy(ctx context.Context, tx *sql.Tx, state reportAnchor, mutatedRows int64) error {
	state.Physical += mutatedRows + 1
	if err := saveReportMetadata(ctx, tx, reportAnchorKey, state); err != nil {
		return err
	}
	actual, _, err := reportRevision(ctx, tx)
	if err != nil {
		return err
	}
	if actual.Source != state.Source || actual.Physical != state.Physical ||
		actual.Generation != state.Generation || actual.Resolver != state.Resolver ||
		!slices.Equal(actual.Changes, state.Changes) {
		return storedIntegrity("reportSource", "unexpected revision during report checkpoint")
	}
	return nil
}

func advanceReportAnchor(ctx context.Context, tx *sql.Tx, state reportAnchor) error {
	return advanceReportAnchorBy(ctx, tx, state, 1)
}

// withFoldedReportAnchor executes a single non-financial app_configuration
// mutation inside a transaction and, when a report anchor already exists and
// the mutation actually modified a row, captures any preceding journal impact
// and folds the single metadata write out of the report input revision.
func (db *DB) withFoldedReportAnchor(ctx context.Context, shouldFold func(tx *sql.Tx) (bool, error), mutate func(tx *sql.Tx) (bool, error)) error {
	return db.withFoldedReportAnchorCount(ctx, shouldFold, func(tx *sql.Tx) (int64, error) {
		mutated, err := mutate(tx)
		if err != nil || !mutated {
			return 0, err
		}
		return 1, nil
	})
}

// withFoldedReportAnchorCount executes a non-financial app_configuration
// mutation returning the exact count of inserted/updated/deleted rows and
// folds all of those writes out of the report input revision.
func (db *DB) withFoldedReportAnchorCount(ctx context.Context, shouldFold func(tx *sql.Tx) (bool, error), mutate func(tx *sql.Tx) (int64, error)) error {
	return db.WithTx(ctx, func(tx *sql.Tx) error {
		var hasAnchor bool
		if err := tx.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM app_configuration WHERE key=?)", reportAnchorKey).Scan(&hasAnchor); err != nil {
			return err
		}
		var state, saved reportAnchor
		fold := hasAnchor
		if fold && shouldFold != nil {
			var err error
			fold, err = shouldFold(tx)
			if err != nil {
				return err
			}
		}
		if fold {
			var err error
			state, saved, err = reportRevision(ctx, tx)
			if err != nil {
				return err
			}
			state, err = withReportImpact(ctx, tx, state, saved)
			if err != nil {
				return err
			}
		}
		mutatedRows, err := mutate(tx)
		if err != nil {
			return err
		}
		if fold && mutatedRows > 0 && saved.Physical != 0 {
			return advanceReportAnchorBy(ctx, tx, state, mutatedRows)
		}
		return nil
	})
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
		result = index.record(state, index.History[0])
		result.Content = c.Content
		result.Changed = changed
		if !changed && previous.VerifiedFrom == c.Source && previous.VerifiedAt.Equal(at) {
			return nil
		}
		if err = saveReportMetadata(ctx, tx, indexKey, index); err != nil {
			return err
		}
		return advanceReportAnchor(ctx, tx, state)
	})
	if err != nil {
		return domain.WealthReportRecord{}, err
	}
	return result, nil
}
