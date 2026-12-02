package sqlite

import (
	"database/sql"
	"fmt"
	"path/filepath"
	"strings"
	"testing"
)

func TestOpenRollsBackAndRetriesNativeV1Migration(t *testing.T) {
	path := filepath.Join(t.TempDir(), "ledger.sqlite")
	db, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	assertNoRetiredObjects := func(conn *sql.DB) {
		t.Helper()
		var count int
		err := conn.QueryRow(`SELECT count(*) FROM sqlite_schema
			WHERE lower(sql) LIKE '%liquidity_policies%'
				OR lower(sql) LIKE '%liquidity_reservations%'
				OR lower(sql) LIKE '%product_operation_reservations%'`).Scan(&count)
		if err != nil || count != 0 {
			t.Fatalf("retired schema objects = %d, error = %v", count, err)
		}
	}
	assertCertified := func(ledger *DB) {
		t.Helper()
		_, certified, err := NewRepository(ledger).verifiedCertifiedTracking(t.Context(), ledger.SQL)
		if err != nil || !certified {
			t.Fatalf("native v2 schema and tracking failed certification: %v, %v", certified, err)
		}
	}
	assertNoRetiredObjects(db.SQL)
	assertCertified(db)

	// Recreate the superseded layout needed by the migration, with a late
	// failure after its table changes and before the schema transaction commits.
	_, err = db.SQL.Exec(fmt.Sprintf(`
		CREATE TABLE liquidity_policies AS SELECT *, 'holding' AS source_kind, NULL AS currency,
			NULL AS accessible_amount_cap FROM product_access_terms;
		DROP TABLE product_access_terms;
		CREATE TABLE liquidity_reservations(id TEXT PRIMARY KEY);
		CREATE TABLE product_operation_reservations(reservation_id TEXT REFERENCES liquidity_reservations(id));
		CREATE INDEX synthetic_reservation_link ON product_operation_reservations(reservation_id);
		INSERT INTO liquidity_reservations VALUES('synthetic');
		INSERT INTO product_operation_reservations VALUES('synthetic');
		INSERT INTO app_configuration VALUES('product.terms-mutation.synthetic',
			'{"command":{"policy":{"accessibleAmountCap":"10"}}}');
		INSERT INTO app_configuration VALUES
			('mcp.plan.removed', '{"type":"liquidity_policy_save"}'),
			('mcp.operation.removed', '{"tool":"commit_reset_liquidity_policy"}'),
			('mcp.plan.keep', '{"type":"change"}'),
			('mcp.operation.keep', '{"tool":"commit_change"}'),
			('mcp.operation.product', '{"tool":"commit_product_terms","result":{"product":{"policy":{"accessibleAmountCap":null,"note":"keep"}}}}');
		PRAGMA user_version=%d;
	`, previousSchemaVersion))
	if err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}

	failed, err := OpenExisting(path)
	if failed != nil {
		failed.Close()
	}
	if err == nil || !strings.Contains(err.Error(), "product terms") {
		t.Fatalf("expected late product terms verification failure, got %v", err)
	}
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	for query, want := range map[string]int{
		"PRAGMA user_version":                                                  previousSchemaVersion,
		"SELECT count(*) FROM liquidity_reservations":                          1,
		"SELECT count(*) FROM product_operation_reservations":                  1,
		"SELECT count(*) FROM sqlite_schema WHERE name='liquidity_policies'":   1,
		"SELECT count(*) FROM sqlite_schema WHERE name='product_access_terms'": 0,
	} {
		var actual int
		if err := raw.QueryRow(query).Scan(&actual); err != nil || actual != want {
			t.Fatalf("%s = %d, want %d, error = %v", query, actual, want, err)
		}
	}
	if _, err := raw.Exec("DELETE FROM app_configuration WHERE key='product.terms-mutation.synthetic'"); err != nil {
		t.Fatal(err)
	}
	if err := raw.Close(); err != nil {
		t.Fatal(err)
	}

	for range 2 {
		upgraded, err := OpenExisting(path)
		if err != nil {
			t.Fatal(err)
		}
		assertNoRetiredObjects(upgraded.SQL)
		assertCertified(upgraded)
		var mcpRows int
		if err := upgraded.SQL.QueryRow(`SELECT count(*) FROM app_configuration WHERE key GLOB 'mcp.*'`).Scan(&mcpRows); err != nil || mcpRows != 3 {
			t.Fatalf("retained MCP rows = %d, error = %v", mcpRows, err)
		}
		var policyNote string
		if err := upgraded.SQL.QueryRow(`SELECT json_extract(value, '$.result.product.policy.note') FROM app_configuration
			WHERE key='mcp.operation.product' AND json_type(value, '$.result.product.policy.accessibleAmountCap') IS NULL`).Scan(&policyNote); err != nil || policyNote != "keep" {
			t.Fatalf("retained product note = %q, error = %v", policyNote, err)
		}
		if err := upgraded.Verify(t.Context()); err != nil {
			upgraded.Close()
			t.Fatal(err)
		}
		if err := upgraded.Close(); err != nil {
			t.Fatal(err)
		}
	}
}
