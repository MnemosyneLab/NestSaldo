package recovery

import (
	"bytes"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture/nativev1"
)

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
	path := filepath.Join(dir, "synthetic-v1.sqlite")
	fixture := nativev1.WriteProductLedger(t, path)

	data, err := os.ReadFile(path)
	mustRestoreFixture(t, err)
	prefs := []byte("{}\n")
	manifest := backup.NewManifest(fixture.AsOf, data, prefs, fixture.Counts)
	manifest.SchemaVersion = 1
	archive := filepath.Join(dir, "synthetic-v1"+backup.FileExt)
	mustRestoreFixture(t, backup.WritePackage(archive, backup.Package{Manifest: manifest, Database: data, Settings: prefs}))
	return archive, fixture.Opened, fixture.Settled
}

func mustRestoreFixture(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
