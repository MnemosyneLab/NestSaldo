package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// SaveDailyValuationSnapshotAndMarkCompleted persists the snapshot and
// advances the completion marker in one transaction so a crash or failure can
// never leave the snapshot stored while the state stays stale.
func (r *Repository) SaveDailyValuationSnapshotAndMarkCompleted(ctx context.Context, snapshot domain.DailyValuationSnapshot, updatedAt time.Time) (bool, error) {
	var state domain.DailySnapshotState
	var stateErr error
	state, stateErr = r.DailySnapshotState(ctx, snapshot.HouseholdID)
	if stateErr == nil {
		if snapshot.InputGeneration == 0 {
			snapshot.InputGeneration = state.InputGeneration
		}
		if snapshot.ResolverPolicyVersion == "" {
			snapshot.ResolverPolicyVersion = state.ResolverPolicyVersion
		}
	}
	return r.saveDailyValuationSnapshotAndMarkCompleted(ctx, snapshot, updatedAt, -1)
}

func (r *Repository) SaveDailyValuationSnapshotAndMarkCompletedAtGeneration(ctx context.Context, snapshot domain.DailyValuationSnapshot, updatedAt time.Time, expectedGeneration int) (bool, error) {
	return r.saveDailyValuationSnapshotAndMarkCompleted(ctx, snapshot, updatedAt, expectedGeneration)
}

func (r *Repository) saveDailyValuationSnapshotAndMarkCompleted(ctx context.Context, snapshot domain.DailyValuationSnapshot, updatedAt time.Time, expectedGeneration int) (bool, error) {
	var appended bool
	err := r.database.WithTx(ctx, func(tx *sql.Tx) error {
		var generation int
		var policy sql.NullString
		if err := tx.QueryRowContext(ctx, `SELECT input_generation, resolver_policy_version FROM history_snapshot_state WHERE household_id = ?`, snapshot.HouseholdID.String()).Scan(&generation, &policy); err != nil {
			return err
		}
		if expectedGeneration >= 0 && generation != expectedGeneration {
			return snapshotGenerationChanged()
		}
		if expectedGeneration < 0 {
			expectedGeneration = generation
		}
		if snapshot.InputGeneration == 0 {
			snapshot.InputGeneration = expectedGeneration
		}
		if snapshot.ResolverPolicyVersion == "" {
			snapshot.ResolverPolicyVersion = policy.String
		}
		var err error
		appended, err = saveDailyValuationSnapshotTx(ctx, tx, snapshot)
		if err != nil {
			return err
		}
		return markDailySnapshotCompletedAtGenerationTx(ctx, tx, snapshot.HouseholdID, snapshot.LocalDate, updatedAt, expectedGeneration)
	})
	return appended, err
}

func saveDailyValuationSnapshotTx(ctx context.Context, tx *sql.Tx, snapshot domain.DailyValuationSnapshot) (bool, error) {
	var existingID, existingHash string
	var existingRevision int
	err := tx.QueryRowContext(ctx, `SELECT id, revision, content_hash FROM daily_valuation_snapshots WHERE household_id = ? AND local_date = ? ORDER BY revision DESC LIMIT 1`, snapshot.HouseholdID.String(), snapshot.LocalDate).Scan(&existingID, &existingRevision, &existingHash)
	if err == nil && existingHash == snapshot.ContentHash {
		policy := snapshot.ResolverPolicyVersion
		if policy == "" {
			policy = domain.MarketDataResolverPolicy
		}
		// The economic payload can be identical after a generation or resolver
		// policy change. Refresh provenance and completeness anyway so a
		// successful rebuild cannot leave a current snapshot incomplete after
		// an invalidation, or complete after an incomplete
		// recalculation. Idempotency is preserved because this is an in-place
		// update, not a new revision.
		_, updateErr := tx.ExecContext(ctx, `UPDATE daily_valuation_snapshots SET input_generation = ?, resolver_policy_version = ?, complete = ?, component_count = ?, missing_count = ?, generation_reason = ? WHERE id = ?`, snapshot.InputGeneration, policy, boolValue(snapshot.Complete), snapshot.ComponentCount, snapshot.MissingCount, snapshot.GenerationReason, existingID)
		return false, updateErr
	}
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}
	if snapshot.ID == "" {
		snapshot.ID = domain.NewDailyValuationSnapshotID()
	}
	if snapshot.Revision == 0 {
		snapshot.Revision = existingRevision + 1
	}
	if snapshot.CreatedAt.IsZero() {
		snapshot.CreatedAt = snapshot.CutoffAt
	}
	if existingID != "" {
		previous, parseErr := domain.ParseDailyValuationSnapshotID(existingID)
		if parseErr != nil {
			return false, parseErr
		}
		snapshot.SupersedesID = &previous
	}
	policy := snapshot.ResolverPolicyVersion
	if policy == "" {
		policy = domain.MarketDataResolverPolicy
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO daily_valuation_snapshots(id, household_id, local_date, cutoff_at, revision, supersedes_id, content_hash, assets_amount, liabilities_amount, net_worth_amount, currency, complete, component_count, missing_count, generation_reason, created_at, input_generation, resolver_policy_version) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, snapshot.ID.String(), snapshot.HouseholdID.String(), snapshot.LocalDate, formatTimestamp(snapshot.CutoffAt), snapshot.Revision, nullableSnapshotID(snapshot.SupersedesID), snapshot.ContentHash, nullableMoneyAmount(snapshot.AssetsAmount), nullableMoneyAmount(snapshot.LiabilitiesAmount), nullableSignedMoneyAmount(snapshot.NetWorthAmount), snapshot.Currency.String(), boolValue(snapshot.Complete), snapshot.ComponentCount, snapshot.MissingCount, snapshot.GenerationReason, formatTimestamp(snapshot.CreatedAt), snapshot.InputGeneration, policy); err != nil {
		return false, err
	}
	for _, item := range snapshot.Items {
		if item.ID == "" {
			item.ID = domain.NewDailyValuationSnapshotItemID()
		}
		var accountType domain.AccountType
		if strings.HasPrefix(item.NativeAmount, "-") || strings.HasPrefix(item.BaseAmountExact, "-") || item.BaseAmount != nil && item.BaseAmount.Amount().IsNegative() {
			if err := tx.QueryRowContext(ctx, `SELECT account_type FROM accounts WHERE id = ? AND household_id = ?`, item.AccountID.String(), snapshot.HouseholdID.String()).Scan(&accountType); err != nil {
				return false, err
			}
		}
		if err := item.ValidateNativeAccountAmount(accountType); err != nil {
			return false, err
		}
		if err := item.ValidateBaseAccountAmount(accountType); err != nil {
			return false, err
		}
		if item.BaseAmount != nil && item.BaseAmount.Amount().IsNegative() && accountType != domain.TypeCreditCard {
			return false, storedIntegrity("baseAmount", "only credit card debt may be negative")
		}
		if err := validateSnapshotItemProvenance(ctx, tx, snapshot.HouseholdID, item); err != nil {
			return false, err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO daily_valuation_snapshot_items(id, snapshot_id, account_id, holding_id, instrument_id, native_amount, native_currency, base_amount, base_currency, quote_id, fx_quote_id, state_observation_id, preference_observation_id, complete, missing_reason, fx_preference_observation_id) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, item.ID.String(), snapshot.ID.String(), item.AccountID.String(), nullableSnapshotHoldingID(item.HoldingID), nullableSnapshotInstrumentID(item.InstrumentID), nullableSnapshotString(item.NativeAmount), nullableSnapshotCurrency(item.NativeCurrency), snapshotItemStoredBaseAmount(item), snapshot.Currency.String(), nullableSnapshotStringPtr(item.QuoteID), nullableSnapshotStringPtr(item.FXQuoteID), nullableSnapshotAccountObservationID(item.StateObservationID), nullableSnapshotPreferenceObservationID(item.PreferenceObservationID), boolValue(item.Complete), nullableSnapshotStringPtr(item.MissingReason), nullableSnapshotFXPreferenceObservationID(item.FXPreferenceObservationID)); err != nil {
			return false, err
		}
	}
	return true, nil
}

func (r *Repository) MarkDailySnapshotCompleted(ctx context.Context, householdID domain.HouseholdID, localDate string, updatedAt time.Time) error {
	return r.database.WithTx(ctx, func(tx *sql.Tx) error {
		return markDailySnapshotCompletedTx(ctx, tx, householdID, localDate, updatedAt)
	})
}

func markDailySnapshotCompletedTx(ctx context.Context, tx *sql.Tx, householdID domain.HouseholdID, localDate string, updatedAt time.Time) error {
	return markDailySnapshotCompletedAtGenerationTx(ctx, tx, householdID, localDate, updatedAt, -1)
}

func markDailySnapshotCompletedAtGenerationTx(ctx context.Context, tx *sql.Tx, householdID domain.HouseholdID, localDate string, updatedAt time.Time, expectedGeneration int) error {
	nextDate, err := nextSnapshotDate(localDate)
	if err != nil {
		return err
	}
	query := `UPDATE history_snapshot_state SET dirty_from = CASE WHEN dirty_from = ? THEN ? ELSE dirty_from END, last_completed_closed_on = CASE WHEN last_completed_closed_on IS NULL OR last_completed_closed_on < ? THEN ? ELSE last_completed_closed_on END, updated_at = ? WHERE household_id = ?`
	args := []any{localDate, nextDate, localDate, localDate, formatTimestamp(updatedAt), householdID.String()}
	if expectedGeneration >= 0 {
		query += ` AND input_generation = ?`
		args = append(args, expectedGeneration)
	}
	result, err := tx.ExecContext(ctx, query, args...)
	if err != nil {
		return err
	}
	if err := requireAffected(result, "history snapshot state"); err != nil {
		if expectedGeneration >= 0 {
			return snapshotGenerationChanged()
		}
		return err
	}
	return nil
}

func (r *Repository) CompleteDailySnapshotRange(ctx context.Context, householdID domain.HouseholdID, targetDate string, updatedAt time.Time) error {
	return r.database.WithTx(ctx, func(tx *sql.Tx) error {
		return completeDailySnapshotRangeTx(ctx, tx, householdID, targetDate, updatedAt, -1)
	})
}

func (r *Repository) CompleteDailySnapshotRangeAtGeneration(ctx context.Context, householdID domain.HouseholdID, targetDate string, updatedAt time.Time, expectedGeneration int) error {
	return r.database.WithTx(ctx, func(tx *sql.Tx) error {
		return completeDailySnapshotRangeTx(ctx, tx, householdID, targetDate, updatedAt, expectedGeneration)
	})
}

func completeDailySnapshotRangeTx(ctx context.Context, tx *sql.Tx, householdID domain.HouseholdID, targetDate string, updatedAt time.Time, expectedGeneration int) error {
	nextDate, err := nextSnapshotDate(targetDate)
	if err != nil {
		return err
	}
	// Completing a bounded batch must only consume the dates that were actually
	// rebuilt. In particular, dirty_from may already point at the next batch
	// because SaveDailyValuationSnapshotAndMarkCompleted advanced it inside the
	// same transaction. Never clear that remaining range just because the
	// current batch ended before dirty_to.
	query := `UPDATE history_snapshot_state SET dirty_from = CASE WHEN dirty_from IS NULL THEN NULL WHEN dirty_to IS NOT NULL AND dirty_to <= ? THEN NULL WHEN dirty_from > ? THEN dirty_from WHEN dirty_to IS NOT NULL AND dirty_to > ? THEN ? ELSE NULL END, dirty_to = CASE WHEN dirty_from IS NULL THEN NULL WHEN dirty_to IS NOT NULL AND dirty_to <= ? THEN NULL WHEN dirty_from > ? THEN dirty_to WHEN dirty_to IS NOT NULL AND dirty_to > ? THEN dirty_to ELSE NULL END, updated_at = ? WHERE household_id = ?`
	args := []any{targetDate, targetDate, targetDate, nextDate, targetDate, targetDate, targetDate, formatTimestamp(updatedAt), householdID.String()}
	if expectedGeneration >= 0 {
		query += ` AND input_generation = ?`
		args = append(args, expectedGeneration)
	}
	result, err := tx.ExecContext(ctx, query, args...)
	if err != nil {
		return err
	}
	if err := requireAffected(result, "history snapshot state"); err != nil && expectedGeneration >= 0 {
		return snapshotGenerationChanged()
	} else if err != nil {
		return err
	}
	return nil
}

func snapshotGenerationChanged() error {
	return &domain.Error{Code: domain.ErrConflict, Field: "inputGeneration", Message: "snapshot input generation changed during rebuild"}
}

func (r *Repository) DailySnapshotState(ctx context.Context, householdID domain.HouseholdID) (domain.DailySnapshotState, error) {
	var dirtyFrom, dirtyTo, lastCompleted, policy sql.NullString
	var generation sql.NullInt64
	if err := r.database.SQL.QueryRowContext(ctx, `SELECT dirty_from, dirty_to, last_completed_closed_on, input_generation, resolver_policy_version FROM history_snapshot_state WHERE household_id = ?`, householdID.String()).Scan(&dirtyFrom, &dirtyTo, &lastCompleted, &generation, &policy); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return domain.DailySnapshotState{}, &domain.Error{Code: domain.ErrNotFound, Message: "history snapshot state was not found"}
		}
		return domain.DailySnapshotState{}, err
	}
	state := domain.DailySnapshotState{HouseholdID: householdID, InputGeneration: int(generation.Int64)}
	if dirtyFrom.Valid {
		state.DirtyFrom = &dirtyFrom.String
	}
	if dirtyTo.Valid {
		state.DirtyTo = &dirtyTo.String
	}
	if lastCompleted.Valid {
		state.LastCompletedClosedOn = &lastCompleted.String
	}
	if policy.Valid {
		state.ResolverPolicyVersion = policy.String
	}
	return state, nil
}

func nextSnapshotDate(localDate string) (string, error) {
	parsed, err := time.Parse("2006-01-02", localDate)
	if err != nil {
		return "", &domain.Error{Code: domain.ErrValidation, Field: "localDate", Message: "snapshot date must use YYYY-MM-DD"}
	}
	return parsed.AddDate(0, 0, 1).Format("2006-01-02"), nil
}

func (r *Repository) ListDailyValuationSnapshots(ctx context.Context, householdID domain.HouseholdID, since, until time.Time) ([]domain.DailyValuationSnapshot, error) {
	return listDailyValuationSnapshotsQuery(ctx, r.database.SQL, householdID, since, until)
}

// ListDailyValuationSnapshotCoverage reads only the latest-revision header
// metadata needed for coverage planning. Snapshot items are never loaded; at
// most one targeted existence check runs for incomplete snapshots whose hash
// could still reflect a legacy funding-gap annotation.
func (r *Repository) ListDailyValuationSnapshotCoverage(ctx context.Context, householdID domain.HouseholdID, since, until time.Time, hashPrefix, fundingGapHashPrefix, fundingGapReason string) ([]domain.DailySnapshotCoverage, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	query := `SELECT id, local_date, revision, content_hash, input_generation, resolver_policy_version, complete FROM daily_valuation_snapshots WHERE household_id = ? AND revision = (SELECT MAX(latest.revision) FROM daily_valuation_snapshots latest WHERE latest.household_id = daily_valuation_snapshots.household_id AND latest.local_date = daily_valuation_snapshots.local_date)`
	args := []any{householdID.String()}
	if !since.IsZero() {
		query += ` AND local_date >= ?`
		args = append(args, since.Format("2006-01-02"))
	}
	if !until.IsZero() {
		query += ` AND local_date <= ?`
		args = append(args, until.Format("2006-01-02"))
	}
	query += ` ORDER BY local_date ASC`
	rows, err := tx.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	var result []domain.DailySnapshotCoverage
	var candidateIDs []string
	indexByID := make(map[string]int)
	for rows.Next() {
		var id, localDate, contentHash string
		var revision, complete int
		var inputGeneration sql.NullInt64
		var resolverPolicy sql.NullString
		if err := rows.Scan(&id, &localDate, &revision, &contentHash, &inputGeneration, &resolverPolicy, &complete); err != nil {
			rows.Close()
			return nil, err
		}
		entry := domain.DailySnapshotCoverage{
			LocalDate:             localDate,
			Revision:              revision,
			ContentHash:           contentHash,
			InputGeneration:       int(inputGeneration.Int64),
			ResolverPolicyVersion: resolverPolicy.String,
			Complete:              complete != 0,
		}
		idx := len(result)
		result = append(result, entry)
		// Only incomplete snapshots on the current base hash version without the
		// v2 funding-gap prefix can carry a legacy funding-gap item annotation.
		if !entry.Complete && fundingGapReason != "" &&
			(hashPrefix == "" || strings.HasPrefix(contentHash, hashPrefix)) &&
			(fundingGapHashPrefix == "" || !strings.HasPrefix(contentHash, fundingGapHashPrefix)) {
			candidateIDs = append(candidateIDs, id)
			indexByID[id] = idx
		}
	}
	readErr := rows.Err()
	closeErr := rows.Close()
	if readErr != nil {
		return nil, readErr
	}
	if closeErr != nil {
		return nil, closeErr
	}
	const batchSize = 900
	for start := 0; start < len(candidateIDs); start += batchSize {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		chunk := candidateIDs[start:min(start+batchSize, len(candidateIDs))]
		clause, inArgs := sqlInArgs(chunk)
		inArgs = append(inArgs, fundingGapReason)
		gapRows, err := tx.QueryContext(ctx, `SELECT DISTINCT snapshot_id FROM daily_valuation_snapshot_items WHERE snapshot_id IN (`+clause+`) AND missing_reason = ?`, inArgs...)
		if err != nil {
			return nil, err
		}
		for gapRows.Next() {
			var snapshotID string
			if err := gapRows.Scan(&snapshotID); err != nil {
				gapRows.Close()
				return nil, err
			}
			if idx, ok := indexByID[snapshotID]; ok {
				result[idx].HasFundingGapItem = true
			}
		}
		gapReadErr := gapRows.Err()
		gapCloseErr := gapRows.Close()
		if gapReadErr != nil {
			return nil, gapReadErr
		}
		if gapCloseErr != nil {
			return nil, gapCloseErr
		}
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return result, nil
}

func (r *Repository) LatestCompleteValuationDate(ctx context.Context, householdID domain.HouseholdID, from, to, hashPrefix string) (string, error) {
	// Filter for completeness after identifying each day's newest revision.
	// A dirty range can contain current-generation rows rebuilt independently.
	var date string
	err := r.database.SQL.QueryRowContext(ctx, `
		SELECT snapshot.local_date
		FROM daily_valuation_snapshots snapshot
		LEFT JOIN history_snapshot_state state ON state.household_id = snapshot.household_id
		WHERE snapshot.household_id = ? AND snapshot.local_date BETWEEN ? AND ?
		  AND snapshot.revision = (
		    SELECT MAX(latest.revision) FROM daily_valuation_snapshots latest
		    WHERE latest.household_id = snapshot.household_id AND latest.local_date = snapshot.local_date
		  )
		  AND snapshot.complete = 1 AND snapshot.net_worth_amount IS NOT NULL
		  AND snapshot.resolver_policy_version = ? AND substr(snapshot.content_hash, 1, length(?)) = ?
		  AND (state.dirty_from IS NULL OR snapshot.local_date < state.dirty_from
		       OR snapshot.local_date > state.dirty_to
		       OR (state.input_generation > 0 AND snapshot.input_generation = state.input_generation))
		ORDER BY snapshot.local_date DESC LIMIT 1
	`, householdID.String(), from, to, domain.MarketDataResolverPolicy, hashPrefix, hashPrefix).Scan(&date)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return date, err
}

func listDailyValuationSnapshotsQuery(ctx context.Context, db queryer, householdID domain.HouseholdID, since, until time.Time) ([]domain.DailyValuationSnapshot, error) {
	return listDailyValuationSnapshotsForAccountQuery(ctx, db, householdID, since, until, "", nil)
}

// accountID is admitted only by the analysis adapter. Other callers remain full.
func listDailyValuationSnapshotsForAccountQuery(ctx context.Context, db queryer, householdID domain.HouseholdID, since, until time.Time, accountID domain.AccountID, known map[domain.AccountID]bool) ([]domain.DailyValuationSnapshot, error) {
	query := `SELECT id, local_date, cutoff_at, revision, supersedes_id, content_hash, assets_amount, liabilities_amount, net_worth_amount, currency, complete, component_count, missing_count, generation_reason, created_at, input_generation, resolver_policy_version FROM daily_valuation_snapshots WHERE household_id = ? AND revision = (SELECT MAX(latest.revision) FROM daily_valuation_snapshots latest WHERE latest.household_id = daily_valuation_snapshots.household_id AND latest.local_date = daily_valuation_snapshots.local_date)`
	args := []any{householdID.String()}
	if !since.IsZero() {
		query += ` AND local_date >= ?`
		args = append(args, since.Format("2006-01-02"))
	}
	if !until.IsZero() {
		query += ` AND local_date <= ?`
		args = append(args, until.Format("2006-01-02"))
	}
	query += ` ORDER BY local_date ASC`
	rows, err := db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var result []domain.DailyValuationSnapshot
	for rows.Next() {
		var id, localDate, cutoffAt, contentHash, currency, generationReason, createdAt string
		var revision, componentCount, missingCount, complete int
		var inputGeneration sql.NullInt64
		var resolverPolicy sql.NullString
		var supersedes, assets, liabilities, netWorth sql.NullString
		if err := rows.Scan(&id, &localDate, &cutoffAt, &revision, &supersedes, &contentHash, &assets, &liabilities, &netWorth, &currency, &complete, &componentCount, &missingCount, &generationReason, &createdAt, &inputGeneration, &resolverPolicy); err != nil {
			return nil, err
		}
		parsedID, err := domain.ParseDailyValuationSnapshotID(id)
		if err != nil {
			return nil, err
		}
		cutoff, err := time.Parse(time.RFC3339Nano, cutoffAt)
		if err != nil {
			return nil, err
		}
		created, err := time.Parse(time.RFC3339Nano, createdAt)
		if err != nil {
			return nil, err
		}
		baseCurrency, err := domain.ParseCurrency(currency)
		if err != nil {
			return nil, err
		}
		snapshot := domain.DailyValuationSnapshot{ID: parsedID, HouseholdID: householdID, LocalDate: localDate, CutoffAt: cutoff.UTC(), Revision: revision, ContentHash: contentHash, Currency: baseCurrency, Complete: complete != 0, ComponentCount: componentCount, MissingCount: missingCount, GenerationReason: generationReason, CreatedAt: created.UTC(), InputGeneration: int(inputGeneration.Int64), ResolverPolicyVersion: resolverPolicy.String}
		if supersedes.Valid && supersedes.String != "" {
			value, parseErr := domain.ParseDailyValuationSnapshotID(supersedes.String)
			if parseErr != nil {
				return nil, parseErr
			}
			snapshot.SupersedesID = &value
		}
		for _, source := range []struct {
			value sql.NullString
			out   **domain.Money
		}{{assets, &snapshot.AssetsAmount}, {liabilities, &snapshot.LiabilitiesAmount}} {
			if !source.value.Valid || source.value.String == "" {
				continue
			}
			value, parseErr := domain.ParseMoney(source.value.String, baseCurrency)
			if parseErr != nil {
				return nil, parseErr
			}
			*source.out = &value
		}
		if netWorth.Valid && netWorth.String != "" {
			value, parseErr := domain.ParseSignedMoney(netWorth.String, baseCurrency)
			if parseErr != nil {
				return nil, parseErr
			}
			snapshot.NetWorthAmount = &value
		}
		result = append(result, snapshot)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	// Incomplete household headers do not identify the missing-data reason.
	// Analysis must inspect every item to distinguish a funding-only gap from
	// unrelated missing evidence before proving activity-backed opening zeroes.
	for _, snapshot := range result {
		if !snapshot.Complete {
			accountID = ""
			break
		}
	}
	if err := attachDailyValuationSnapshotItemsForAccount(ctx, db, result, accountID, known); err != nil {
		return nil, err
	}
	return result, nil
}

func attachDailyValuationSnapshotItems(ctx context.Context, query queryer, snapshots []domain.DailyValuationSnapshot) error {
	return attachDailyValuationSnapshotItemsForAccount(ctx, query, snapshots, "", nil)
}

func attachDailyValuationSnapshotItemsForAccount(ctx context.Context, query queryer, snapshots []domain.DailyValuationSnapshot, accountID domain.AccountID, known map[domain.AccountID]bool) error {
	if len(snapshots) == 0 {
		return nil
	}
	ids := make([]string, len(snapshots))
	indexByID := make(map[string]int, len(snapshots))
	currencies := make(map[string]domain.CurrencyCode, len(snapshots))
	for index := range snapshots {
		id := snapshots[index].ID.String()
		ids[index] = id
		indexByID[id] = index
		currencies[id] = snapshots[index].Currency
		if accountID == "" && snapshots[index].ComponentCount > 0 {
			snapshots[index].Items = make([]domain.DailyValuationSnapshotItem, 0, snapshots[index].ComponentCount)
		} else {
			snapshots[index].Items = nil
		}
	}
	clause, args := sqlInArgs(ids)
	// Inspect raw historical IDs before filtering. A current account filter is
	// not evidence that every historical component has resolvable metadata.
	if accountID != "" {
		rows, err := query.QueryContext(ctx, `SELECT DISTINCT account_id FROM daily_valuation_snapshot_items WHERE snapshot_id IN (`+clause+`)`, args...)
		if err != nil {
			return err
		}
		for rows.Next() {
			var id string
			if err := rows.Scan(&id); err != nil {
				rows.Close()
				return err
			}
			if !known[domain.AccountID(id)] {
				accountID = ""
			}
		}
		readErr := rows.Err()
		closeErr := rows.Close()
		if readErr != nil {
			return readErr
		}
		if closeErr != nil {
			return closeErr
		}
	}
	accountClause := ""
	if accountID != "" {
		accountClause = " AND i.account_id = ?"
		args = append(args, accountID.String())
	}
	rows, err := query.QueryContext(ctx, `SELECT i.snapshot_id, i.id, i.account_id, i.holding_id, i.instrument_id, i.native_amount, i.native_currency, i.base_amount, i.base_currency, i.quote_id, i.fx_quote_id, i.state_observation_id, i.preference_observation_id, i.complete, i.missing_reason, i.fx_preference_observation_id, a.tracking_mode, a.account_type FROM daily_valuation_snapshot_items i JOIN accounts a ON a.id = i.account_id WHERE i.snapshot_id IN (`+clause+`)`+accountClause+` ORDER BY i.snapshot_id, i.account_id, i.id`, args...)
	if err != nil {
		return err
	}
	defer rows.Close()
	cache := newSnapshotItemScanCache()
	for rows.Next() {
		var snapshotID, id, rowAccountID, trackingMode, accountType string
		var holdingID, instrumentID, nativeAmount, nativeCurrency, baseAmount, rowBaseCurrency, quoteID, fxQuoteID, stateObservationID, preferenceObservationID, missingReason, fxPreferenceObservationID sql.NullString
		var complete int
		if err := rows.Scan(&snapshotID, &id, &rowAccountID, &holdingID, &instrumentID, &nativeAmount, &nativeCurrency, &baseAmount, &rowBaseCurrency, &quoteID, &fxQuoteID, &stateObservationID, &preferenceObservationID, &complete, &missingReason, &fxPreferenceObservationID, &trackingMode, &accountType); err != nil {
			return err
		}
		index, ok := indexByID[snapshotID]
		if !ok {
			continue
		}
		item, err := cache.scanItem(id, snapshots[index].ID, rowAccountID, holdingID, instrumentID, nativeAmount, nativeCurrency, baseAmount, rowBaseCurrency, quoteID, fxQuoteID, stateObservationID, preferenceObservationID, complete, missingReason, fxPreferenceObservationID, trackingMode, domain.AccountType(accountType), currencies[snapshotID])
		if err != nil {
			return err
		}
		snapshots[index].Items = append(snapshots[index].Items, item)
	}
	return rows.Err()
}

type snapshotNativeAmountKey struct {
	raw         string
	accountType domain.AccountType
}

type snapshotBaseAmountKey struct {
	raw         string
	currency    domain.CurrencyCode
	accountType domain.AccountType
}

type snapshotParsedBaseAmount struct {
	exact string
	money domain.Money
}

// snapshotItemScanCache deduplicates repeated immutable ID, currency, and
// canonical amount validations within a single snapshot-items query. Every
// distinct stored string still passes the full domain validator.
type snapshotItemScanCache struct {
	accounts         map[string]domain.AccountID
	holdings         map[string]domain.HoldingID
	instruments      map[string]domain.InstrumentID
	stateObs         map[string]domain.AccountStateObservationID
	prefObs          map[string]domain.InstrumentPreferenceObservationID
	fxPrefObs        map[string]domain.FXPreferenceObservationID
	currencies       map[string]domain.CurrencyCode
	validatedNatives map[snapshotNativeAmountKey]struct{}
	parsedBases      map[snapshotBaseAmountKey]snapshotParsedBaseAmount
}

func newSnapshotItemScanCache() *snapshotItemScanCache {
	return &snapshotItemScanCache{
		accounts:         make(map[string]domain.AccountID, 16),
		holdings:         make(map[string]domain.HoldingID, 64),
		instruments:      make(map[string]domain.InstrumentID, 32),
		stateObs:         make(map[string]domain.AccountStateObservationID, 32),
		prefObs:          make(map[string]domain.InstrumentPreferenceObservationID, 32),
		fxPrefObs:        make(map[string]domain.FXPreferenceObservationID, 16),
		currencies:       make(map[string]domain.CurrencyCode, 8),
		validatedNatives: make(map[snapshotNativeAmountKey]struct{}, 128),
		parsedBases:      make(map[snapshotBaseAmountKey]snapshotParsedBaseAmount, 128),
	}
}

func (c *snapshotItemScanCache) parseCurrency(raw string) (domain.CurrencyCode, error) {
	if code, ok := c.currencies[raw]; ok {
		return code, nil
	}
	code, err := domain.ParseCurrency(raw)
	if err != nil {
		return "", err
	}
	c.currencies[raw] = code
	return code, nil
}

func (c *snapshotItemScanCache) scanItem(id string, snapshotID domain.DailyValuationSnapshotID, accountID string, holdingID, instrumentID, nativeAmount, nativeCurrency, baseAmount, rowBaseCurrency, quoteID, fxQuoteID, stateObservationID, preferenceObservationID sql.NullString, complete int, missingReason, fxPreferenceObservationID sql.NullString, trackingMode string, accountType domain.AccountType, baseCurrency domain.CurrencyCode) (domain.DailyValuationSnapshotItem, error) {
	parsedID, err := domain.ParseDailyValuationSnapshotItemID(id)
	if err != nil {
		return domain.DailyValuationSnapshotItem{}, err
	}
	parsedAccount, ok := c.accounts[accountID]
	if !ok {
		parsedAccount, err = domain.ParseAccountID(accountID)
		if err != nil {
			return domain.DailyValuationSnapshotItem{}, err
		}
		c.accounts[accountID] = parsedAccount
	}
	item := domain.DailyValuationSnapshotItem{ID: parsedID, SnapshotID: snapshotID, AccountID: parsedAccount, Complete: complete != 0}
	if holdingID.Valid && holdingID.String != "" {
		value, ok := c.holdings[holdingID.String]
		if !ok {
			value, err = domain.ParseHoldingID(holdingID.String)
			if err != nil {
				return domain.DailyValuationSnapshotItem{}, err
			}
			c.holdings[holdingID.String] = value
		}
		copied := value
		item.HoldingID = &copied
	}
	if instrumentID.Valid && instrumentID.String != "" {
		value, ok := c.instruments[instrumentID.String]
		if !ok {
			value, err = domain.ParseInstrumentID(instrumentID.String)
			if err != nil {
				return domain.DailyValuationSnapshotItem{}, err
			}
			c.instruments[instrumentID.String] = value
		}
		copied := value
		item.InstrumentID = &copied
	}
	if nativeCurrency.Valid && nativeCurrency.String != "" {
		currency, parseErr := c.parseCurrency(nativeCurrency.String)
		if parseErr != nil {
			return domain.DailyValuationSnapshotItem{}, parseErr
		}
		item.NativeCurrency = currency
	}
	if nativeAmount.Valid && nativeAmount.String != "" {
		item.NativeAmount = nativeAmount.String
		key := snapshotNativeAmountKey{raw: nativeAmount.String, accountType: accountType}
		if _, ok := c.validatedNatives[key]; !ok {
			if parseErr := item.ValidateNativeAccountAmount(accountType); parseErr != nil {
				return domain.DailyValuationSnapshotItem{}, parseErr
			}
			c.validatedNatives[key] = struct{}{}
		}
	}
	if baseAmount.Valid && baseAmount.String != "" {
		currency := baseCurrency
		if rowBaseCurrency.Valid && rowBaseCurrency.String != "" {
			currency, err = c.parseCurrency(rowBaseCurrency.String)
			if err != nil {
				return domain.DailyValuationSnapshotItem{}, err
			}
		}
		key := snapshotBaseAmountKey{raw: baseAmount.String, currency: currency, accountType: accountType}
		parsed, ok := c.parsedBases[key]
		if !ok {
			exact, rounded, parseErr := domain.ParseAccountBaseMoney(baseAmount.String, currency, accountType)
			if parseErr != nil {
				return domain.DailyValuationSnapshotItem{}, parseErr
			}
			parsed = snapshotParsedBaseAmount{exact: exact, money: rounded}
			c.parsedBases[key] = parsed
		}
		item.BaseAmountExact = parsed.exact
		rounded := parsed.money
		item.BaseAmount = &rounded
	}
	if quoteID.Valid && quoteID.String != "" {
		item.QuoteID = &quoteID.String
	}
	if fxQuoteID.Valid && fxQuoteID.String != "" {
		item.FXQuoteID = &fxQuoteID.String
	}
	if stateObservationID.Valid && stateObservationID.String != "" {
		value, ok := c.stateObs[stateObservationID.String]
		if !ok {
			value, err = domain.ParseAccountStateObservationID(stateObservationID.String)
			if err != nil {
				return domain.DailyValuationSnapshotItem{}, err
			}
			c.stateObs[stateObservationID.String] = value
		}
		copied := value
		item.StateObservationID = &copied
	}
	if preferenceObservationID.Valid && preferenceObservationID.String != "" {
		value, ok := c.prefObs[preferenceObservationID.String]
		if !ok {
			value, err = domain.ParseInstrumentPreferenceObservationID(preferenceObservationID.String)
			if err != nil {
				return domain.DailyValuationSnapshotItem{}, err
			}
			c.prefObs[preferenceObservationID.String] = value
		}
		copied := value
		item.PreferenceObservationID = &copied
	}
	if fxPreferenceObservationID.Valid && fxPreferenceObservationID.String != "" {
		value, ok := c.fxPrefObs[fxPreferenceObservationID.String]
		if !ok {
			value, err = domain.ParseFXPreferenceObservationID(fxPreferenceObservationID.String)
			if err != nil {
				return domain.DailyValuationSnapshotItem{}, err
			}
			c.fxPrefObs[fxPreferenceObservationID.String] = value
		}
		copied := value
		item.FXPreferenceObservationID = &copied
	}
	if missingReason.Valid && missingReason.String != "" {
		item.MissingReason = &missingReason.String
	}
	if trackingMode != string(domain.TrackingHoldings) {
		item.ClassificationBasis = domain.ClassificationCurrentMetadataDerived
	}
	return item, nil
}

func snapshotItemStoredBaseAmount(item domain.DailyValuationSnapshotItem) any {
	if item.BaseAmountExact != "" {
		return item.BaseAmountExact
	}
	return nullableMoneyAmount(item.BaseAmount)
}

func nullableSnapshotID(value *domain.DailyValuationSnapshotID) any {
	if value == nil {
		return nil
	}
	return value.String()
}

func nullableSnapshotHoldingID(value *domain.HoldingID) any {
	if value == nil {
		return nil
	}
	return value.String()
}

func nullableSnapshotInstrumentID(value *domain.InstrumentID) any {
	if value == nil {
		return nil
	}
	return value.String()
}

func nullableSnapshotAccountObservationID(value *domain.AccountStateObservationID) any {
	if value == nil {
		return nil
	}
	return value.String()
}

func nullableSnapshotPreferenceObservationID(value *domain.InstrumentPreferenceObservationID) any {
	if value == nil {
		return nil
	}
	return value.String()
}

func nullableSnapshotFXPreferenceObservationID(value *domain.FXPreferenceObservationID) any {
	if value == nil {
		return nil
	}
	return value.String()
}

func validateSnapshotItemProvenance(ctx context.Context, tx *sql.Tx, householdID domain.HouseholdID, item domain.DailyValuationSnapshotItem) error {
	if item.QuoteID != nil && *item.QuoteID != "" {
		quoteID, err := domain.ParseInstrumentQuoteID(*item.QuoteID)
		if err != nil {
			return asStoredIntegrity("quoteId", err)
		}
		if err := requireHouseholdRow(ctx, tx, `SELECT COUNT(*) FROM instrument_quotes q JOIN instruments i ON i.id = q.instrument_id WHERE q.id = ? AND i.household_id = ?`, quoteID.String(), householdID.String(), "quoteId", "snapshot quote provenance does not exist in this household"); err != nil {
			return err
		}
	}
	if item.FXQuoteID != nil && *item.FXQuoteID != "" {
		fxQuoteID, err := domain.ParseFXQuoteID(*item.FXQuoteID)
		if err != nil {
			return asStoredIntegrity("fxQuoteId", err)
		}
		if err := requireHouseholdRow(ctx, tx, `SELECT COUNT(*) FROM fx_quotes WHERE id = ? AND household_id = ?`, fxQuoteID.String(), householdID.String(), "fxQuoteId", "snapshot FX quote provenance does not exist in this household"); err != nil {
			return err
		}
	}
	if item.StateObservationID != nil {
		if err := requireHouseholdRow(ctx, tx, `SELECT COUNT(*) FROM account_state_observations o JOIN accounts a ON a.id = o.account_id WHERE o.id = ? AND a.household_id = ?`, item.StateObservationID.String(), householdID.String(), "stateObservationId", "snapshot account-state provenance does not exist in this household"); err != nil {
			return err
		}
	}
	if item.PreferenceObservationID != nil {
		if err := requireHouseholdRow(ctx, tx, `SELECT COUNT(*) FROM instrument_preference_observations o JOIN instruments i ON i.id = o.instrument_id WHERE o.id = ? AND i.household_id = ?`, item.PreferenceObservationID.String(), householdID.String(), "preferenceObservationId", "snapshot instrument-preference provenance does not exist in this household"); err != nil {
			return err
		}
	}
	if item.FXPreferenceObservationID != nil {
		if err := requireHouseholdRow(ctx, tx, `SELECT COUNT(*) FROM fx_preference_observations WHERE id = ? AND household_id = ?`, item.FXPreferenceObservationID.String(), householdID.String(), "fxPreferenceObservationId", "snapshot FX-preference provenance does not exist in this household"); err != nil {
			return err
		}
	}
	return nil
}

func nullableSnapshotString(value string) any {
	if value == "" {
		return nil
	}
	return value
}

func nullableSnapshotStringPtr(value *string) any {
	if value == nil {
		return nil
	}
	return *value
}

func nullableSnapshotCurrency(value domain.CurrencyCode) any {
	if value == "" {
		return nil
	}
	return value.String()
}
