package sqlite

import (
	"context"
	"database/sql"
	"errors"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

func desktopPlanKey(household, family, id string) string {
	return "reconciliation.desktop." + household + "." + family + "." + id
}

func (r *Repository) SaveReconciliationPlan(ctx context.Context, household, family, id string, raw []byte) error {
	return r.database.WithTx(ctx, func(tx *sql.Tx) error {
		// The journal deliberately redacts configuration keys, so only this
		// transaction can prove the insert is a preview. Capture any preceding
		// changes first. The eventual commit of an adjustment is still tracked.
		state, saved, err := reportRevision(ctx, tx)
		if err != nil {
			return err
		}
		state, err = withReportImpact(ctx, tx, state, saved)
		if err != nil {
			return err
		}
		// Immutable registration: a reused identity must never replace its reviewed body.
		if _, err := tx.ExecContext(ctx, "INSERT INTO app_configuration(key,value) VALUES(?,?)", desktopPlanKey(household, family, id), string(raw)); err != nil {
			return err
		}
		if saved.Physical == 0 {
			// Only report publication can establish the first checkpoint.
			return nil
		}
		return advanceReportAnchor(ctx, tx, state)
	})
}

func (r *Repository) LoadReconciliationPlan(ctx context.Context, household, family, id string) ([]byte, error) {
	var raw []byte
	err := r.database.SQL.QueryRowContext(ctx, "SELECT value FROM app_configuration WHERE key=?", desktopPlanKey(household, family, id)).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, &domain.Error{Code: domain.ErrStalePreview, Field: "planId", Message: "reviewed plan unavailable; outcome remains unknown"}
	}
	return raw, err
}
func (r *Repository) ReconciliationReceiptByID(ctx context.Context, household, id string) (*domain.ReconciliationSession, error) {
	var raw string
	err := r.database.SQL.QueryRowContext(ctx, "SELECT result FROM reconciliation_receipts WHERE household_id=? AND operation_id=?", household, id).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var v domain.ReconciliationSession
	err = jsoncodec.Unmarshal([]byte(raw), &v)
	return &v, err
}
