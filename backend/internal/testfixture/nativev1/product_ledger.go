// Package nativev1 builds synthetic legacy ledgers for restore and startup tests.
package nativev1

import (
	"context"
	"crypto/sha256"
	"database/sql"
	_ "embed"
	"fmt"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture"
)

//go:embed product_schema.sql
var nativeV1ProductSchema string

type ProductLedger struct {
	Opened, Settled application.ProductOperationReceipt
	Counts          sqlite.EntityCounts
	AsOf            time.Time
}

// WriteProductLedger writes a legacy ledger with a settled deposit and its
// linked acquisition, redemption and interest activities.
func WriteProductLedger(t *testing.T, path string) ProductLedger {
	t.Helper()
	ctx := t.Context()
	db, err := sqlite.Open(path)
	requireFixture(t, err)
	t.Cleanup(func() { _ = db.Close() })

	now := time.Date(2026, 10, 1, 12, 0, 0, 0, time.UTC)
	app := testfixture.NewService(&testfixture.BaselineRepository{Repository: testfixture.Repository(db)})
	testfixture.SetClock(app, func() time.Time { return now })
	requireFixture(t, app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: "Synthetic v1 archive", BaseCurrency: "USD", MemberNames: []string{"Owner"},
	}))
	boot, err := app.Bootstrap(ctx)
	requireFixture(t, err)
	account, err := testfixture.CreateAccount(app, ctx, application.AccountInput{
		Name: "Synthetic bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "holdings",
		DefaultCurrency: "USD", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID},
	})
	requireFixture(t, err)
	_, err = testfixture.AppendAccountCashValue(app, ctx, account.Account.ID, "1500", "USD", now.Format(time.RFC3339))
	requireFixture(t, err)
	_, err = testfixture.CaptureSyntheticOrigin(app, ctx, "UTC")
	requireFixture(t, err)
	post := func(command application.ProductCommand) application.ProductOperationReceipt {
		t.Helper()
		preview, err := app.PreviewProductOperation(ctx, command)
		requireFixture(t, err)
		receipt, err := app.RecordProductOperation(ctx, command, domain.NewProductOperationID().String(), preview.ReviewedStateHash)
		requireFixture(t, err)
		return receipt
	}

	maturity, calendar, principal, interest, fee, days := "2026-10-02", "calendar", "1000", "15", "0", 0
	now = now.Add(time.Hour)
	opened := post(application.ProductCommand{Kind: domain.ProductOpOpen, Open: &application.OpenProductCommand{
		AccountID: account.Account.ID.String(), Currency: "USD", Principal: principal,
		Terms:  application.ProductTermsInput{Kind: "term_deposit", Name: "Synthetic matured deposit", StartOn: "2026-10-01", MaturityOn: &maturity, InterestMode: "none"},
		Policy: application.ProductPolicyInput{AccessKind: "on_date", UnlockOn: &maturity, DayBasis: &calendar, SettlementDays: &days, NormalExitFee: &fee, EarlyKind: "not_allowed"},
	}})
	now = now.Add(24 * time.Hour)
	settled := post(application.ProductCommand{Kind: domain.ProductOpSettle, Settle: &application.SettleProductCommand{
		ProductID: opened.ProductIDs[0].String(), ReturnedPrincipal: &principal, Interest: &interest,
	}})

	// Start from real product/ledger records, then give this synthetic fixture
	// the old DDL and the legacy reservation link, evidence and request hash.
	tx, err := db.SQL.BeginTx(ctx, nil)
	requireFixture(t, err)
	defer tx.Rollback()
	installLegacyProductSchema(t, ctx, tx)
	const reservationID = "a33adc38-d4e5-44a6-9d39-9985f80ba35d"
	productID, settledID := opened.ProductIDs[0].String(), settled.OperationID.String()
	createdAt, releasedAt := now.Add(-time.Hour).Format(time.RFC3339), now.Format(time.RFC3339)
	_, err = tx.ExecContext(ctx, `INSERT INTO liquidity_reservations
		SELECT ?, household_id, 'holding', account_id, holding_id, currency,
			'Synthetic settled reserve', '75', 2, ?, ?, ?
		FROM product_contracts WHERE id=?`, reservationID, createdAt, releasedAt, releasedAt, productID)
	requireFixture(t, err)
	_, err = tx.ExecContext(ctx, "INSERT INTO product_operation_reservations VALUES(?,?,NULL,?,2)", settledID, reservationID, releasedAt)
	requireFixture(t, err)
	var command string
	requireFixture(t, tx.QueryRowContext(ctx, `SELECT json_set(request_json, '$.settle.releaseReservationIds', json_array(?))
		FROM product_operations WHERE id=?`, reservationID, settledID).Scan(&command))
	hash := fmt.Sprintf("%x", sha256.Sum256([]byte(command)))
	_, err = tx.ExecContext(ctx, `UPDATE product_operations SET request_json=?, payload_sha256=?,
		result_json=json_set(result_json, '$.commandSha', ?, '$.beforeReservations',
			json_array(json_object('ID', ?, 'Label', 'Synthetic settled reserve', 'Revision', 1)))
		WHERE id=?`, command, hash, hash, reservationID, settledID)
	requireFixture(t, err)
	_, err = tx.ExecContext(ctx, `UPDATE reconciliation_financial_changes
		SET evidence=json_set(evidence, '$.result', json((SELECT result_json FROM product_operations WHERE id=?)))
		WHERE family='product_operation' AND fact_id=?`, settledID, settledID)
	requireFixture(t, err)
	requireFixture(t, tx.Commit())
	counts, err := db.EntityCounts(ctx)
	requireFixture(t, err)
	requireFixture(t, db.Close())

	return ProductLedger{Opened: opened, Settled: settled, Counts: counts, AsOf: now}
}

// WriteEmptyLedger writes the schema of a legacy ledger before onboarding.
func WriteEmptyLedger(t *testing.T, path string) {
	t.Helper()
	ctx := t.Context()
	db, err := sqlite.Open(path)
	requireFixture(t, err)
	t.Cleanup(func() { _ = db.Close() })
	tx, err := db.SQL.BeginTx(ctx, nil)
	requireFixture(t, err)
	defer tx.Rollback()
	installLegacyProductSchema(t, ctx, tx)
	requireFixture(t, tx.Commit())
	requireFixture(t, db.Close())
}

func installLegacyProductSchema(t *testing.T, ctx context.Context, tx *sql.Tx) {
	t.Helper()
	_, err := tx.ExecContext(ctx, nativeV1ProductSchema)
	requireFixture(t, err)
	_, err = tx.ExecContext(ctx, `
		INSERT INTO liquidity_policies
			SELECT id, household_id, 'holding', account_id, holding_id, NULL, access_kind,
				unlock_on, settlement_days, day_basis, receipt_on_override, NULL, normal_exit_fee, early_kind,
				early_settlement_days, early_day_basis, early_fee, early_amount_mode, early_gross_amount,
				confirmed_at, note, revision, created_at, updated_at FROM product_access_terms;
		DROP TABLE product_access_terms;
		PRAGMA user_version=1;
	`)
	requireFixture(t, err)
}

func requireFixture(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
