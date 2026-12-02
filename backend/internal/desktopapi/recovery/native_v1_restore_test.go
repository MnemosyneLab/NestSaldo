package recovery

import (
	"bytes"
	"crypto/sha256"
	_ "embed"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture"
)

//go:embed testdata/native_v1_product_schema.sql
var nativeV1ProductSchema string

func TestRestoreNativeV1ArchiveWithSettledProduct(t *testing.T) {
	ctx := t.Context()
	dir := t.TempDir()
	archive, opened, settled := writeNativeV1ProductBackup(t, dir)
	originalArchive, err := os.ReadFile(archive)
	mustRestoreFixture(t, err)

	live := filepath.Join(dir, "live.sqlite")
	current, err := sqlite.Open(live)
	mustRestoreFixture(t, err)
	mustRestoreFixture(t, current.Close())
	originalLive, err := os.ReadFile(live)
	mustRestoreFixture(t, err)
	service := newTestRecovery(t, live, memoryDialogs{open: archive}, nil)
	preview, err := service.InspectBackup()
	mustRestoreFixture(t, err)
	if preview.Cancelled || preview.FormatVersion != 2 || preview.SchemaVersion != 1 ||
		preview.BackupHousehold != "Synthetic v1 archive" || preview.BackupActivities != 3 {
		t.Fatalf("legacy preview: %+v", preview)
	}

	// This is the discard path used by the native restore dialog.
	service.recovery.DiscardPreview(preview.Token)
	confirm := RestoreConfirmRequest{Token: preview.Token, Confirmation: "RESTORE", Acknowledged: true}
	if _, err := service.ConfirmRestore(confirm); err == nil {
		t.Fatal("discarded restore preview was confirmed")
	}
	afterCancel, err := os.ReadFile(live)
	mustRestoreFixture(t, err)
	if !bytes.Equal(originalLive, afterCancel) {
		t.Fatal("cancel changed the existing ledger")
	}
	staged, err := filepath.Glob(filepath.Join(dir, ".nestworth-restore-*"+backup.FileExt))
	mustRestoreFixture(t, err)
	if len(staged) != 0 {
		t.Fatalf("cancel left a staged backup: %v", staged)
	}

	preview, err = service.InspectBackup()
	mustRestoreFixture(t, err)
	confirm.Token = preview.Token
	result, err := service.ConfirmRestore(confirm)
	mustRestoreFixture(t, err)
	if !result.RestartRequired {
		t.Fatal("confirmed install did not require restart")
	}
	journal, err := backup.ReadJournal(live)
	mustRestoreFixture(t, err)
	safety, err := os.ReadFile(filepath.Join(dir, journal.SafetyName))
	mustRestoreFixture(t, err)
	if !bytes.Equal(originalLive, safety) {
		t.Fatal("install did not preserve the pre-restore ledger")
	}
	mustRestoreFixture(t, backup.ReconcileOnStartup(live, nil))
	afterInstall, err := os.ReadFile(archive)
	mustRestoreFixture(t, err)
	if !bytes.Equal(originalArchive, afterInstall) {
		t.Fatal("restore changed the source archive")
	}

	restored, err := sqlite.OpenReadOnlyForVerify(live)
	mustRestoreFixture(t, err)
	defer restored.Close()
	mustRestoreFixture(t, restored.Verify(ctx))
	app := application.NewService(sqlite.NewRepository(restored))
	product, err := app.Product(ctx, opened.ProductIDs[0])
	mustRestoreFixture(t, err)
	if product.Contract.State != domain.ProductStateSettled || product.Contract.Name != "Synthetic matured deposit" ||
		product.Policy.UnlockOn == nil || *product.Policy.UnlockOn != "2026-10-02" {
		t.Fatalf("restored product or contractual terms: %+v", product)
	}
	for _, operation := range []application.ProductOperationReceipt{opened, settled} {
		rows, err := restored.SQL.QueryContext(ctx, `
			SELECT a.id FROM product_operation_activities l JOIN activities a ON a.id=l.activity_id
			JOIN product_operations o ON o.id=l.operation_id
			WHERE o.id=? AND l.product_id=? AND o.kind=?
			  AND json_type(o.result_json, '$.beforeReservations') IS NULL
			  AND json_type(o.request_json, '$.settle.releaseReservationIds') IS NULL
			ORDER BY l.sequence`, operation.OperationID.String(), opened.ProductIDs[0].String(), operation.Kind)
		mustRestoreFixture(t, err)
		var linked []domain.ActivityID
		for rows.Next() {
			var id domain.ActivityID
			mustRestoreFixture(t, rows.Scan(&id))
			linked = append(linked, id)
		}
		mustRestoreFixture(t, rows.Close())
		mustRestoreFixture(t, rows.Err())
		if !slices.Equal(linked, operation.ActivityIDs) {
			t.Fatalf("restored %s activity links = %v, want %v", operation.Kind, linked, operation.ActivityIDs)
		}
	}
	var retired int
	mustRestoreFixture(t, restored.SQL.QueryRowContext(ctx, `SELECT count(*) FROM sqlite_schema
		WHERE sql LIKE '%liquidity_reservations%' OR sql LIKE '%product_operation_reservations%'
			OR sql LIKE '%liquidity_policies%'`).Scan(&retired))
	if retired != 0 {
		t.Fatalf("restored ledger has %d retired objects", retired)
	}
}

func writeNativeV1ProductBackup(t *testing.T, dir string) (string, application.ProductOperationReceipt, application.ProductOperationReceipt) {
	t.Helper()
	ctx := t.Context()
	path := filepath.Join(dir, "synthetic-v1.sqlite")
	db, err := sqlite.Open(path)
	mustRestoreFixture(t, err)
	t.Cleanup(func() { _ = db.Close() })

	now := time.Date(2026, 10, 1, 12, 0, 0, 0, time.UTC)
	app := testfixture.NewService(&testfixture.BaselineRepository{Repository: testfixture.Repository(db)})
	testfixture.SetClock(app, func() time.Time { return now })
	mustRestoreFixture(t, app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: "Synthetic v1 archive", BaseCurrency: "USD", MemberNames: []string{"Owner"},
	}))
	boot, err := app.Bootstrap(ctx)
	mustRestoreFixture(t, err)
	account, err := testfixture.CreateAccount(app, ctx, application.AccountInput{
		Name: "Synthetic bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "holdings",
		DefaultCurrency: "USD", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID},
	})
	mustRestoreFixture(t, err)
	_, err = testfixture.AppendAccountCashValue(app, ctx, account.Account.ID, "1500", "USD", now.Format(time.RFC3339))
	mustRestoreFixture(t, err)
	_, err = testfixture.CaptureSyntheticOrigin(app, ctx, "UTC")
	mustRestoreFixture(t, err)
	post := func(command application.ProductCommand) application.ProductOperationReceipt {
		t.Helper()
		preview, err := app.PreviewProductOperation(ctx, command)
		mustRestoreFixture(t, err)
		receipt, err := app.RecordProductOperation(ctx, command, domain.NewProductOperationID().String(), preview.ReviewedStateHash)
		mustRestoreFixture(t, err)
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
	mustRestoreFixture(t, err)
	defer tx.Rollback()
	_, err = tx.ExecContext(ctx, nativeV1ProductSchema)
	mustRestoreFixture(t, err)
	_, err = tx.ExecContext(ctx, `
		INSERT INTO liquidity_policies
			SELECT id, household_id, 'holding', account_id, holding_id, NULL, access_kind,
				unlock_on, settlement_days, day_basis, receipt_on_override, NULL, normal_exit_fee, early_kind,
				early_settlement_days, early_day_basis, early_fee, early_amount_mode, early_gross_amount,
				confirmed_at, note, revision, created_at, updated_at FROM product_access_terms;
		DROP TABLE product_access_terms;
		PRAGMA user_version=1;
	`)
	mustRestoreFixture(t, err)
	const reservationID = "a33adc38-d4e5-44a6-9d39-9985f80ba35d"
	productID, settledID := opened.ProductIDs[0].String(), settled.OperationID.String()
	createdAt, releasedAt := now.Add(-time.Hour).Format(time.RFC3339), now.Format(time.RFC3339)
	_, err = tx.ExecContext(ctx, `INSERT INTO liquidity_reservations
		SELECT ?, household_id, 'holding', account_id, holding_id, currency,
			'Synthetic settled reserve', '75', 2, ?, ?, ?
		FROM product_contracts WHERE id=?`, reservationID, createdAt, releasedAt, releasedAt, productID)
	mustRestoreFixture(t, err)
	_, err = tx.ExecContext(ctx, "INSERT INTO product_operation_reservations VALUES(?,?,NULL,?,2)", settledID, reservationID, releasedAt)
	mustRestoreFixture(t, err)
	var command string
	mustRestoreFixture(t, tx.QueryRowContext(ctx, `SELECT json_set(request_json, '$.settle.releaseReservationIds', json_array(?))
		FROM product_operations WHERE id=?`, reservationID, settledID).Scan(&command))
	hash := fmt.Sprintf("%x", sha256.Sum256([]byte(command)))
	_, err = tx.ExecContext(ctx, `UPDATE product_operations SET request_json=?, payload_sha256=?,
		result_json=json_set(result_json, '$.commandSha', ?, '$.beforeReservations',
			json_array(json_object('ID', ?, 'Label', 'Synthetic settled reserve', 'Revision', 1)))
		WHERE id=?`, command, hash, hash, reservationID, settledID)
	mustRestoreFixture(t, err)
	_, err = tx.ExecContext(ctx, `UPDATE reconciliation_financial_changes
		SET evidence=json_set(evidence, '$.result', json((SELECT result_json FROM product_operations WHERE id=?)))
		WHERE family='product_operation' AND fact_id=?`, settledID, settledID)
	mustRestoreFixture(t, err)
	mustRestoreFixture(t, tx.Commit())
	counts, err := db.EntityCounts(ctx)
	mustRestoreFixture(t, err)
	mustRestoreFixture(t, db.Close())

	data, err := os.ReadFile(path)
	mustRestoreFixture(t, err)
	prefs := []byte("{}\n")
	manifest := backup.NewManifest(now, data, prefs, counts)
	manifest.SchemaVersion = 1
	archive := filepath.Join(dir, "synthetic-v1"+backup.FileExt)
	mustRestoreFixture(t, backup.WritePackage(archive, backup.Package{Manifest: manifest, Database: data, Settings: prefs}))
	return archive, opened, settled
}

func mustRestoreFixture(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
