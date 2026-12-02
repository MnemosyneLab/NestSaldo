package main

import (
	"bytes"
	"database/sql"
	"errors"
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

func TestNativeStartupUpgradesV1UnderInstanceLockAndReopens(t *testing.T) {
	dir := t.TempDir()
	database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
	fixture := nativev1.WriteProductLedger(t, database)
	original, err := os.ReadFile(database)
	requireStartupFixture(t, err)
	unlock, err := backup.AcquireInstanceLock(database)
	requireStartupFixture(t, err)
	blocked, _, openErr := openStartup(database, preferences, "UTC")
	requireStartupFixture(t, unlock())
	if blocked != nil {
		_ = blocked.close()
		t.Fatal("startup opened a locked v1 ledger")
	}
	assertStartupError(t, openErr, "ledger_in_use", "")
	assertStartupLedgerBytes(t, database, original)
	assertStartupAbsent(t, preferences)

	for _, attempt := range []string{"first open", "reopen"} {
		t.Run(attempt, func(t *testing.T) {
			s, info, err := openStartup(database, preferences, "UTC")
			requireStartupFixture(t, err)
			t.Cleanup(func() { requireStartupFixture(t, s.close()) })
			if info.State != "ready" || s.db == nil || s.management.app == nil {
				t.Fatalf("startup did not return a ready session: %+v", info)
			}
			if release, err := backup.AcquireInstanceLock(database); !errors.Is(err, backup.ErrAlreadyRunning) {
				if release != nil {
					_ = release()
				}
				t.Fatalf("ready session released the instance lock: %v", err)
			}
			var version int
			requireStartupFixture(t, s.db.SQL.QueryRow("PRAGMA user_version").Scan(&version))
			if version != sqlite.CurrentSchemaVersion {
				t.Fatalf("schema version = %d, want %d", version, sqlite.CurrentSchemaVersion)
			}

			productID := fixture.Opened.ProductIDs[0]
			product, err := s.management.app.Product(t.Context(), productID)
			requireStartupFixture(t, err)
			if product.Contract.State != domain.ProductStateSettled ||
				product.Policy.UnlockOn == nil || *product.Policy.UnlockOn != "2026-10-02" {
				t.Fatalf("settled product or terms disappeared: %+v", product)
			}
			for _, op := range []application.ProductOperationReceipt{fixture.Opened, fixture.Settled} {
				rows, err := s.db.SQL.Query(`SELECT a.id FROM product_operation_activities l
					JOIN activities a ON a.id=l.activity_id
					WHERE l.product_id=? AND l.operation_id=? ORDER BY l.sequence`, productID, op.OperationID)
				requireStartupFixture(t, err)
				var ids []domain.ActivityID
				for rows.Next() {
					var id domain.ActivityID
					requireStartupFixture(t, rows.Scan(&id))
					ids = append(ids, id)
				}
				requireStartupFixture(t, rows.Close())
				requireStartupFixture(t, rows.Err())
				if !slices.Equal(ids, op.ActivityIDs) {
					t.Fatalf("%s activities = %v, want %v", op.Kind, ids, op.ActivityIDs)
				}
			}
			var retired int
			requireStartupFixture(t, s.db.SQL.QueryRow(`SELECT count(*) FROM sqlite_schema
				WHERE name IN ('liquidity_policies','liquidity_reservations','product_operation_reservations')`).Scan(&retired))
			if retired != 0 {
				t.Fatalf("ready ledger has %d retired tables", retired)
			}
		})
	}
}

func TestNativeStartupRejectsFailedV1UpgradeAndUnsupportedLedgers(t *testing.T) {
	for _, tc := range []struct {
		name, faultSQL string
		version        int
	}{
		{"migration fails after table changes", "UPDATE product_operations SET payload_sha256=printf('%064d',0) WHERE kind='settle'", 1},
		{"foreign application with v1", "PRAGMA application_id=0", 1},
		{"unknown older native version", "PRAGMA user_version=0", 0},
		{"future native version", "PRAGMA user_version=99", 99},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
			nativev1.WriteProductLedger(t, database)
			raw, err := sql.Open("sqlite", database)
			requireStartupFixture(t, err)
			_, err = raw.Exec(tc.faultSQL)
			requireStartupFixture(t, err)
			requireStartupFixture(t, raw.Close())
			original, err := os.ReadFile(database)
			requireStartupFixture(t, err)

			for range 2 {
				s, _, err := openStartup(database, preferences, "UTC")
				if s != nil {
					_ = s.close()
					t.Fatal("startup accepted a damaged or unsupported ledger")
				}
				assertStartupError(t, err, "ledger_unavailable", "databasePath")
				assertStartupLedgerBytes(t, database, original)
				assertStartupAbsent(t, preferences)
			}

			raw, err = sql.Open("sqlite", database)
			requireStartupFixture(t, err)
			defer raw.Close()
			var version, legacyLinks int
			requireStartupFixture(t, raw.QueryRow("PRAGMA user_version").Scan(&version))
			requireStartupFixture(t, raw.QueryRow("SELECT count(*) FROM product_operation_reservations").Scan(&legacyLinks))
			if version != tc.version || legacyLinks != 1 {
				t.Fatalf("failed startup changed source schema or rows: version %d, links %d", version, legacyLinks)
			}
		})
	}
}

func requireStartupFixture(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func assertStartupLedgerBytes(t *testing.T, database string, original []byte) {
	t.Helper()
	after, err := os.ReadFile(database)
	requireStartupFixture(t, err)
	if !bytes.Equal(after, original) {
		t.Fatal("startup changed the original ledger")
	}
}

func TestNativeStartupV1WithoutHousehold(t *testing.T) {
	for _, orphan := range []bool{false, true} {
		name := "empty"
		if orphan {
			name = "stored rows"
		}
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
			nativev1.WriteEmptyLedger(t, database)
			if orphan {
				raw, err := sql.Open("sqlite", database)
				requireStartupFixture(t, err)
				// This record would be removed by the v1 migration. Its presence
				// must still block onboarding for a ledger with no household.
				_, err = raw.Exec(`INSERT INTO app_configuration VALUES
					('mcp.plan.synthetic', '{"type":"liquidity_policy_save"}')`)
				requireStartupFixture(t, err)
				requireStartupFixture(t, raw.Close())
			}
			original, err := os.ReadFile(database)
			requireStartupFixture(t, err)
			s, info, err := openStartup(database, preferences, "UTC")
			if s != nil {
				t.Cleanup(func() { requireStartupFixture(t, s.close()) })
			}
			if orphan {
				assertStartupError(t, err, "ledger_unavailable", "databasePath")
				if s != nil {
					t.Fatal("startup accepted a legacy ledger with orphan configuration")
				}
				assertStartupLedgerBytes(t, database, original)
				assertStartupAbsent(t, preferences)
				return
			}
			requireStartupFixture(t, err)
			if s == nil || s.db != nil || info.State != "empty" {
				t.Fatalf("genuinely empty legacy ledger did not reach onboarding: %+v", info)
			}
			db, err := sqlite.OpenReadOnlyForVerify(database)
			requireStartupFixture(t, err)
			requireStartupFixture(t, db.Close())
			assertStartupAbsent(t, preferences)
		})
	}
}
