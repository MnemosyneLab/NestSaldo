package sqlite

import (
	"context"
	"database/sql"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func (r *Repository) ReadLiquiditySnapshot(ctx context.Context) (domain.LiquiditySnapshot, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return domain.LiquiditySnapshot{}, err
	}
	defer tx.Rollback()
	if domain.IsBoundedRead(ctx) {
		for _, table := range []string{"accounts", "holdings", "instruments", "members", "institutions", "account_groups", "account_ownership", "account_cash_values", "fx_preferences", "product_access_terms", "product_contracts"} {
			if err := checkReadTableBudget(ctx, tx, table, "1=1"); err != nil {
				return domain.LiquiditySnapshot{}, err
			}
		}
	}
	portfolio, err := readPortfolioSnapshotQuery(ctx, tx, domain.AccountFilter{IncludeArchived: true})
	if err != nil {
		return domain.LiquiditySnapshot{}, err
	}
	snapshot := domain.LiquiditySnapshot{Portfolio: portfolio}
	if portfolio.Household == nil {
		if err := tx.Commit(); err != nil {
			return domain.LiquiditySnapshot{}, err
		}
		return snapshot, nil
	}
	policies, err := listLiquidityPoliciesQuery(ctx, tx, portfolio.Household.ID)
	if err != nil {
		return domain.LiquiditySnapshot{}, err
	}
	contracts, err := listProductContractsQuery(ctx, tx, portfolio.Household.ID)
	if err != nil {
		return domain.LiquiditySnapshot{}, err
	}
	snapshot.Policies = policies
	snapshot.Contracts = contracts
	if err := tx.Commit(); err != nil {
		return domain.LiquiditySnapshot{}, err
	}
	return snapshot, nil
}

func (r *Repository) ListLiquidityPolicies(ctx context.Context, householdID domain.HouseholdID) ([]domain.LiquidityPolicy, error) {
	return listLiquidityPoliciesQuery(ctx, r.database.SQL, householdID)
}

func listProductContractsQuery(ctx context.Context, query queryer, householdID domain.HouseholdID) ([]domain.ProductContract, error) {
	statement := productContractSelect
	rows, err := query.QueryContext(ctx, statement+` WHERE household_id = ? ORDER BY created_at, id`, householdID.String())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []domain.ProductContract{}
	for rows.Next() {
		contract, err := scanProductContract(rows)
		if err != nil {
			return nil, err
		}
		result = append(result, contract)
	}
	return result, rows.Err()
}

func listLiquidityPoliciesQuery(ctx context.Context, query queryer, householdID domain.HouseholdID) ([]domain.LiquidityPolicy, error) {
	rows, err := query.QueryContext(ctx, `SELECT p.id, p.household_id, p.account_id, p.holding_id, p.access_kind, p.unlock_on, p.settlement_days, p.day_basis, p.receipt_on_override, p.normal_exit_fee, p.early_kind, p.early_settlement_days, p.early_day_basis, p.early_fee, p.early_amount_mode, p.early_gross_amount, p.confirmed_at, p.note, p.revision, p.created_at, p.updated_at, c.currency FROM product_access_terms p JOIN product_contracts c ON c.holding_id = p.holding_id WHERE p.household_id = ? ORDER BY p.created_at, p.id`, householdID.String())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []domain.LiquidityPolicy{}
	for rows.Next() {
		policy, err := scanLiquidityPolicy(rows)
		if err != nil {
			return nil, err
		}
		result = append(result, policy)
	}
	return result, rows.Err()
}

func upsertLiquidityPolicyTx(ctx context.Context, tx *sql.Tx, policy domain.LiquidityPolicy) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO product_access_terms(id, household_id, account_id, holding_id, access_kind, unlock_on, settlement_days, day_basis, receipt_on_override, normal_exit_fee, early_kind, early_settlement_days, early_day_basis, early_fee, early_amount_mode, early_gross_amount, confirmed_at, note, revision, created_at, updated_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET access_kind = excluded.access_kind, unlock_on = excluded.unlock_on, settlement_days = excluded.settlement_days, day_basis = excluded.day_basis, receipt_on_override = excluded.receipt_on_override, normal_exit_fee = excluded.normal_exit_fee, early_kind = excluded.early_kind, early_settlement_days = excluded.early_settlement_days, early_day_basis = excluded.early_day_basis, early_fee = excluded.early_fee, early_amount_mode = excluded.early_amount_mode, early_gross_amount = excluded.early_gross_amount, confirmed_at = excluded.confirmed_at, note = excluded.note, revision = excluded.revision, updated_at = excluded.updated_at`,
		policy.ID.String(), policy.HouseholdID.String(), policy.Source.AccountID.String(), nullableID(policy.Source.HoldingID), string(policy.AccessKind), nullableString(policy.UnlockOn), nullableInt(policy.SettlementDays), nullableDayBasis(policy.DayBasis), nullableString(policy.ReceiptOnOverride), nullableMoneyAmount(policy.NormalExitFee), string(policy.EarlyKind), nullableInt(policy.EarlySettlementDays), nullableDayBasis(policy.EarlyDayBasis), nullableMoneyAmount(policy.EarlyFee), nullableEarlyMode(policy.EarlyAmountMode), nullableMoneyAmount(policy.EarlyGrossAmount), nullableTime(policy.ConfirmedAt), nullableString(policy.Note), policy.Revision, formatTimestamp(policy.CreatedAt), formatTimestamp(policy.UpdatedAt))
	return err
}

func scanLiquidityPolicy(row scanner) (domain.LiquidityPolicy, error) {
	var id, householdID, accountID, holdingID, accessKind, earlyKind, createdAt, updatedAt string
	var unlockOn, dayBasis, receiptOverride, fee, earlyBasis, earlyFee, earlyMode, earlyGross, confirmedAt, note sql.NullString
	var settlement, earlySettlement sql.NullInt64
	var revision int
	var amountCurrency string
	if err := row.Scan(&id, &householdID, &accountID, &holdingID, &accessKind, &unlockOn, &settlement, &dayBasis, &receiptOverride, &fee, &earlyKind, &earlySettlement, &earlyBasis, &earlyFee, &earlyMode, &earlyGross, &confirmedAt, &note, &revision, &createdAt, &updatedAt, &amountCurrency); err != nil {
		return domain.LiquidityPolicy{}, err
	}
	parsedID, err := domain.ParseLiquidityPolicyID(id)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	parsedHousehold, err := domain.ParseHouseholdID(householdID)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	parsedAccount, err := domain.ParseAccountID(accountID)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	parsedHolding, err := domain.ParseHoldingID(holdingID)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	source := domain.HoldingSourceRef(parsedAccount, parsedHolding)
	parsedAccess, err := domain.ParseAccessKind(accessKind)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	parsedEarly, err := domain.ParseEarlyKind(earlyKind)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	created, err := time.Parse(time.RFC3339Nano, createdAt)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	updated, err := time.Parse(time.RFC3339Nano, updatedAt)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	policy := domain.LiquidityPolicy{ID: parsedID, HouseholdID: parsedHousehold, Source: source, AccessKind: parsedAccess, EarlyKind: parsedEarly, Revision: revision, CreatedAt: created, UpdatedAt: updated}
	policy.UnlockOn = nullableStringValue(unlockOn)
	policy.ReceiptOnOverride = nullableStringValue(receiptOverride)
	policy.Note = nullableStringValue(note)
	if settlement.Valid {
		value := int(settlement.Int64)
		policy.SettlementDays = &value
	}
	if dayBasis.Valid {
		parsed, err := domain.ParseDayBasis(dayBasis.String)
		if err != nil {
			return domain.LiquidityPolicy{}, err
		}
		policy.DayBasis = &parsed
	}
	if earlySettlement.Valid {
		value := int(earlySettlement.Int64)
		policy.EarlySettlementDays = &value
	}
	if earlyBasis.Valid {
		parsed, err := domain.ParseDayBasis(earlyBasis.String)
		if err != nil {
			return domain.LiquidityPolicy{}, err
		}
		policy.EarlyDayBasis = &parsed
	}
	if earlyMode.Valid {
		parsed, err := domain.ParseEarlyAmountMode(earlyMode.String)
		if err != nil {
			return domain.LiquidityPolicy{}, err
		}
		policy.EarlyAmountMode = &parsed
	}
	if confirmedAt.Valid {
		parsed, err := time.Parse(time.RFC3339Nano, confirmedAt.String)
		if err != nil {
			return domain.LiquidityPolicy{}, err
		}
		policy.ConfirmedAt = &parsed
	}
	currencyCode, err := domain.ParseCurrency(amountCurrency)
	if err != nil {
		return domain.LiquidityPolicy{}, err
	}
	if fee.Valid {
		money, err := domain.ParseMoney(fee.String, currencyCode)
		if err != nil {
			return domain.LiquidityPolicy{}, err
		}
		policy.NormalExitFee = &money
	}
	if earlyFee.Valid {
		money, err := domain.ParseMoney(earlyFee.String, currencyCode)
		if err != nil {
			return domain.LiquidityPolicy{}, err
		}
		policy.EarlyFee = &money
	}
	if earlyGross.Valid {
		money, err := domain.ParseMoney(earlyGross.String, currencyCode)
		if err != nil {
			return domain.LiquidityPolicy{}, err
		}
		policy.EarlyGrossAmount = &money
	}
	return policy, nil
}

func nullableInt(value *int) any {
	if value == nil {
		return nil
	}
	return *value
}

func nullableDayBasis(value *domain.DayBasis) any {
	if value == nil {
		return nil
	}
	return string(*value)
}

func nullableEarlyMode(value *domain.EarlyAmountMode) any {
	if value == nil {
		return nil
	}
	return string(*value)
}
