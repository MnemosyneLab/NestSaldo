//go:build wailsledgerimport

package main

import (
	"context"
	"fmt"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
)

func rebuildReview(ctx context.Context, app *application.Service, db *sqlite.DB, report *Report) error {
	count := report.TransformedRows["investment_review_rules"]
	if count == 0 && report.TransformedRows["investment_review_control"] == 0 {
		return nil
	}
	// Validate every condition version, including versions still referenced by
	// old episodes. The native engine evaluates the current version of a rule.
	if err := validateReviewVersions(ctx, db); err != nil {
		return err
	}
	var read int
	cursor := ""
	for {
		page, err := app.ListReviewRulesV2(ctx, cursor, 100)
		if err != nil {
			return err
		}
		read += len(page)
		if len(page) < 100 {
			break
		}
		cursor = string(page[len(page)-1].ID)
	}
	if read != count {
		return fmt.Errorf("native rule reader found %d of %d rules; check the saved current condition versions", read, count)
	}
	result, err := app.ReconcileInvestmentReviewsV2(ctx)
	if err != nil {
		return err
	}
	report.ReviewPairs, report.ReviewDays = result.RuleInstrumentCount, result.DayCount
	return nil
}

func validateReviewVersions(ctx context.Context, db *sqlite.DB) error {
	rows, err := db.SQL.QueryContext(ctx, `SELECT rule_id,condition_version,spec_version,canonical_spec_json,semantic_hash
		FROM investment_review_rule_versions ORDER BY rule_id,condition_version`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var id, raw, storedHash string
		var condition, version int
		if err := rows.Scan(&id, &condition, &version, &raw, &storedHash); err != nil {
			return err
		}
		spec, err := domain.DecodeReviewRuleSpec([]byte(raw))
		if err != nil || spec.SpecVersion != version {
			return fmt.Errorf("review rule %s condition %d has an incompatible specification", id, condition)
		}
		hash, err := spec.SemanticHash()
		if err != nil || hash != storedHash {
			return fmt.Errorf("review rule %s condition %d has an invalid semantic hash", id, condition)
		}
	}
	return rows.Err()
}
