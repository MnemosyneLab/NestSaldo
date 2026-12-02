package sqlite

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"fmt"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
)

// SupportsBackupSchema reports whether a native archive can be opened or upgraded.
func SupportsBackupSchema(version int) bool {
	return version == CurrentSchemaVersion || version == previousSchemaVersion
}

func isUpgradeableSchema(application, version int) bool {
	return application == applicationID && version == previousSchemaVersion
}

func migrateNativeSchema(ctx context.Context, db *sql.DB, beforeMigration func(context.Context, *sql.Tx) error) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	identity, version, err := readSchemaIdentity(ctx, tx)
	if err != nil {
		return err
	}
	switch {
	case isUpgradeableSchema(identity, version):
		if beforeMigration != nil {
			if err := beforeMigration(ctx, tx); err != nil {
				return err
			}
		}
		if err := removeLegacyReservationData(ctx, tx); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, fmt.Sprintf("PRAGMA user_version=%d", CurrentSchemaVersion)); err != nil {
			return err
		}
	case unsupportedSchema(identity, version) != "":
		return fmt.Errorf("unsupported native schema during migration: %d", version)
	}

	if err := verifySchema(ctx, tx); err != nil {
		return err
	}
	return tx.Commit()
}

// PrepareExtractedBackup migrates a private staging copy when required. The archive
// is still verified against its original manifest and is never rewritten.
func PrepareExtractedBackup(ctx context.Context, path string, version int) error {
	identity, actual, err := readDatabaseHeader(path)
	if err != nil || identity != applicationID || actual != version {
		return &domain.Error{Code: domain.ErrBackupSchemaUnsupported, Message: "backup manifest and database schema do not agree"}
	}
	if !isUpgradeableSchema(identity, actual) {
		return nil
	}
	db, err := OpenExisting(path)
	if err != nil {
		return &domain.Error{Code: domain.ErrBackupIntegrityFailed, Message: "backup database could not be migrated"}
	}
	checkpointErr := db.CheckpointWAL(ctx)
	closeErr := db.Close()
	if checkpointErr != nil {
		return checkpointErr
	}
	return closeErr
}

// PrepareRestoreJournalCandidate upgrades a staging or replacement group from a
// pending restore produced by a previous version. It never opens the safety copy.
func PrepareRestoreJournalCandidate(ctx context.Context, path string) error {
	identity, version, err := readDatabaseHeader(path)
	if err != nil || !isUpgradeableSchema(identity, version) {
		return err
	}
	return PrepareExtractedBackup(ctx, path, version)
}

func removeLegacyReservationData(ctx context.Context, tx *sql.Tx) error {
	// Drop the child first so normal foreign-key enforcement stays enabled.
	if _, err := tx.ExecContext(ctx, `DROP TABLE product_operation_reservations;
		DROP TABLE liquidity_reservations;`); err != nil {
		return err
	}
	if err := migrateProductAccessTerms(ctx, tx); err != nil {
		return err
	}
	if err := NormalizeLegacyProductOperationEvidence(ctx, tx); err != nil {
		return err
	}

	if err := NormalizeLegacyProductTermsEvidence(ctx, tx); err != nil {
		return err
	}

	if err := removeLegacyAgentPlans(ctx, tx); err != nil {
		return err
	}

	// The source journal must be contiguous. Discard the prefix through the last
	// obsolete event and invalidate review caches without touching business facts.
	_, err := tx.ExecContext(ctx, `
		UPDATE financial_source_revision
		SET journal_floor = MAX(journal_floor, COALESCE((
			SELECT MAX(c.revision) FROM financial_source_changes c
			WHERE c.household_id = financial_source_revision.household_id
			  AND c.source_table IN ('liquidity_reservations', 'product_operation_reservations', 'liquidity_policies')
		), journal_floor)), tracking_epoch = lower(hex(randomblob(16)));
		DELETE FROM financial_source_changes
		WHERE revision <= (SELECT journal_floor FROM financial_source_revision r
			WHERE r.household_id = financial_source_changes.household_id);
		UPDATE investment_review_control
		SET projection_status = CASE WHEN projection_status = 'needs_repair' THEN 'needs_repair' ELSE 'pending' END,
			published_input_fingerprint = NULL, published_on = NULL;
	`)
	return err
}

// removeLegacyAgentPlans retires only the former capability's private state.
func removeLegacyAgentPlans(ctx context.Context, tx *sql.Tx) error {
	_, err := tx.ExecContext(ctx, `
		DELETE FROM app_configuration
		WHERE (key GLOB 'mcp.plan.*' AND (CASE WHEN json_valid(value) THEN json_extract(value, '$.type') END) IN ('liquidity_policy_save', 'liquidity_policy_reset'))
		   OR (key GLOB 'mcp.operation.*' AND (CASE WHEN json_valid(value) THEN json_extract(value, '$.tool') END) IN ('commit_save_liquidity_policy', 'commit_reset_liquidity_policy'));
		DELETE FROM app_configuration
		WHERE key GLOB 'mcp.plan.*' AND (CASE WHEN json_valid(value) THEN json_extract(value, '$.type') END) = 'product_operation'
		  AND (json_array_length(value, '$.command.settle.releaseReservationIds') > 0
		    OR json_array_length(value, '$.command.renew.settle.releaseReservationIds') > 0);
		UPDATE app_configuration
		SET value = json_remove(value, '$.command.settle.releaseReservationIds', '$.command.renew.settle.releaseReservationIds',
			'$.command.open.policy.accessibleAmountCap', '$.command.recordExisting.policy.accessibleAmountCap',
			'$.command.renew.policy.accessibleAmountCap')
		WHERE key GLOB 'mcp.plan.*' AND (CASE WHEN json_valid(value) THEN json_extract(value, '$.type') END) = 'product_operation';
		UPDATE app_configuration
		SET value = json_remove(value, '$.input.policy.accessibleAmountCap')
		WHERE key GLOB 'mcp.plan.*' AND (CASE WHEN json_valid(value) THEN json_extract(value, '$.type') END) = 'product_terms';
		UPDATE app_configuration
		SET value = json_remove(value, '$.result.product.policy.accessibleAmountCap')
		WHERE key GLOB 'mcp.operation.*' AND (CASE WHEN json_valid(value) THEN json_extract(value, '$.tool') END) = 'commit_product_terms';
		UPDATE app_configuration
		SET value = json_set(value, '$.error', json_object('code', 'conflict', 'message', 'Create a new preview using the current product terms.'))
		WHERE key GLOB 'mcp.operation.*' AND (CASE WHEN json_valid(value) THEN json_extract(value, '$.tool') END) = 'commit_product_operation'
		  AND json_extract(value, '$.error.code') = 'unresolved_reservation_release';
	`)
	return err
}

func migrateProductAccessTerms(ctx context.Context, tx *sql.Tx) error {
	raw, err := schemaFS.ReadFile("product_access_schema.sql")
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, string(raw)); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO product_access_terms(id, household_id, account_id, holding_id, access_kind, unlock_on, settlement_days, day_basis, receipt_on_override, normal_exit_fee, early_kind, early_settlement_days, early_day_basis, early_fee, early_amount_mode, early_gross_amount, confirmed_at, note, revision, created_at, updated_at)
		SELECT id, household_id, account_id, holding_id, access_kind, unlock_on, settlement_days, day_basis, receipt_on_override, normal_exit_fee, early_kind, early_settlement_days, early_day_basis, early_fee, early_amount_mode, early_gross_amount, confirmed_at, note, revision, created_at, updated_at FROM liquidity_policies p
		WHERE p.source_kind = 'holding' AND p.currency IS NULL
		  AND EXISTS (SELECT 1 FROM product_contracts c WHERE c.holding_id = p.holding_id
		    AND c.account_id = p.account_id AND c.household_id = p.household_id);
		DROP TABLE liquidity_policies;`); err != nil {
		return err
	}
	raw, err = schemaFS.ReadFile("product_access_triggers.sql")
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, string(raw)); err != nil {
		return err
	}
	for _, op := range []string{"insert", "update", "delete"} {
		if _, err := tx.ExecContext(ctx, financialTriggerStatements()["financial_source_product_access_terms_"+op]); err != nil {
			return err
		}
	}
	return nil
}

// NormalizeLegacyProductOperationEvidence removes obsolete release references from
// retained receipts and their canonical requests. Financial, product, and activity
// IDs and the original review hash are kept. The caller owns the transaction.
func NormalizeLegacyProductOperationEvidence(ctx context.Context, tx *sql.Tx) error {
	rows, err := tx.QueryContext(ctx, `
		SELECT id, request_json, payload_sha256, COALESCE(json_extract(result_json, '$.commandSha'), ''), json_remove(request_json, '$.settle.releaseReservationIds', '$.renew.settle.releaseReservationIds',
			'$.open.policy.accessibleAmountCap', '$.recordExisting.policy.accessibleAmountCap', '$.renew.policy.accessibleAmountCap')
		FROM product_operations
		WHERE kind IN ('settle','renew','undo','open','record_existing','receive_interest')
		  AND (json_type(request_json, '$.settle.releaseReservationIds') IS NOT NULL
		    OR json_type(request_json, '$.renew.settle.releaseReservationIds') IS NOT NULL
		    OR json_type(result_json, '$.beforeReservations') IS NOT NULL
		    OR json_type(request_json, '$.open.policy.accessibleAmountCap') IS NOT NULL
		    OR json_type(request_json, '$.recordExisting.policy.accessibleAmountCap') IS NOT NULL
		    OR json_type(request_json, '$.renew.policy.accessibleAmountCap') IS NOT NULL)`)
	if err != nil {
		return err
	}
	type update struct{ id, original, payloadSHA, commandSHA, request string }
	var updates []update
	for rows.Next() {
		var row update
		if err := rows.Scan(&row.id, &row.original, &row.payloadSHA, &row.commandSHA, &row.request); err != nil {
			rows.Close()
			return err
		}
		updates = append(updates, row)
	}
	if err := rows.Close(); err != nil {
		return err
	}
	if err := rows.Err(); err != nil {
		return err
	}
	for _, row := range updates {
		oldDigest := sha256.Sum256([]byte(row.original))
		if row.payloadSHA != hex.EncodeToString(oldDigest[:]) || row.commandSHA != row.payloadSHA {
			return fmt.Errorf("legacy product operation evidence failed verification")
		}
		digest := sha256.Sum256([]byte(row.request))
		hash := hex.EncodeToString(digest[:])
		if _, err := tx.ExecContext(ctx, `UPDATE product_operations
			SET request_json = ?, payload_sha256 = ?,
				result_json = json_set(json_remove(result_json, '$.beforeReservations'), '$.commandSha', ?)
			WHERE id = ?`, row.request, hash, hash, row.id); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, `UPDATE product_operations
		SET result_json = json_set(result_json, '$.afterPolicies', json((
			SELECT json_group_array(json(json_remove(p.value, '$.AccessibleAmountCap')))
			FROM json_each(result_json, '$.afterPolicies') p)))
		WHERE EXISTS (SELECT 1 FROM json_each(result_json, '$.afterPolicies') p
			WHERE json_type(p.value, '$.AccessibleAmountCap') IS NOT NULL)`); err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `UPDATE reconciliation_financial_changes
		SET evidence = json_set(evidence, '$.result', json((SELECT result_json FROM product_operations WHERE id = fact_id)))
		WHERE family = 'product_operation' AND EXISTS (SELECT 1 FROM product_operations WHERE id = fact_id)
		  AND (json_type(evidence, '$.result.beforeReservations') IS NOT NULL OR EXISTS (
			SELECT 1 FROM json_each(evidence, '$.result.afterPolicies') p WHERE json_type(p.value, '$.AccessibleAmountCap') IS NOT NULL))`)
	return err
}

// NormalizeLegacyProductTermsEvidence verifies the original binding before
// resealing retained command and receipt evidence without the retired cap.
func NormalizeLegacyProductTermsEvidence(ctx context.Context, tx *sql.Tx) error {
	rows, err := tx.QueryContext(ctx, `SELECT key, value, json_remove(value, '$.evidenceSha256'),
		json_remove(json_extract(value, '$.command'), '$.policy.accessibleAmountCap')
		FROM app_configuration WHERE key GLOB 'product.terms-mutation.*' AND
		(json_type(value, '$.command.policy.accessibleAmountCap') IS NOT NULL
		 OR json_type(value, '$.receipt.policy.AccessibleAmountCap') IS NOT NULL)`)
	if err != nil {
		return err
	}
	type record struct{ key, raw, unsealed, command string }
	var records []record
	for rows.Next() {
		var r record
		if err := rows.Scan(&r.key, &r.raw, &r.unsealed, &r.command); err != nil {
			rows.Close()
			return err
		}
		records = append(records, r)
	}
	if err := rows.Close(); err != nil {
		return err
	}
	if err := rows.Err(); err != nil {
		return err
	}
	for _, r := range records {
		var prior domain.ProductTermsMutation
		if err := jsoncodec.Unmarshal([]byte(r.raw), &prior); err != nil {
			return err
		}
		oldPayload := sha256.Sum256(prior.CommandJSON)
		oldEvidence := sha256.Sum256([]byte(r.unsealed))
		if prior.PayloadSHA256 != hex.EncodeToString(oldPayload[:]) || prior.EvidenceSHA256 != hex.EncodeToString(oldEvidence[:]) {
			return fmt.Errorf("legacy product terms evidence failed verification")
		}
		next, err := domain.NewProductTermsMutation(prior.ID, prior.HouseholdID, []byte(r.command), prior.Receipt, prior.CreatedAt)
		if err != nil {
			return err
		}
		raw, err := jsoncodec.Marshal(next)
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE app_configuration SET value = ? WHERE key = ?", string(raw), r.key); err != nil {
			return err
		}
	}
	return nil
}
