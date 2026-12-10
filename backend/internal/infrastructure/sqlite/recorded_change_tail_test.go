package sqlite

import (
	"context"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestRecordedChangeTailOnlyAcceptsOrderedNativeTimestamps(t *testing.T) {
	ctx := context.Background()
	db, repo, household, account, instrument := seedPortfolioRepository(t)
	candidate := time.Date(2026, 10, 1, 7, 30, 0, 900_000_000, time.UTC)
	id := domain.NewActivityID().String()
	holding := domain.NewHoldingID().String()
	const before = "2026-10-01T07:29:59.000Z"
	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO holdings(id,account_id,instrument_id,quantity,created_at,updated_at)
		VALUES(?,?,?,'1',?,?)`, holding, account.ID.String(), instrument.ID.String(), before, before); err != nil {
		t.Fatal(err)
	}

	for _, source := range []struct {
		table, insert string
		args          []any
	}{
		{"activities", `INSERT INTO activities(id,household_id,kind,reason,effective_at,effective_local_date,created_at) VALUES(?,?,'cash_in','contribution',?,'2026-10-01',?)`, []any{id, household.ID.String(), before, before}},
		{"account_values", `INSERT INTO account_values(id,account_id,value_kind,amount,currency,effective_at,created_at) VALUES(?,?,'balance','1','CNY',?,?)`, []any{id, account.ID.String(), before, before}},
		{"account_cash_values", `INSERT INTO account_cash_values(id,account_id,amount,currency,effective_at,created_at) VALUES(?,?,'1','CNY',?,?)`, []any{id, account.ID.String(), before, before}},
		{"holding_quantity_values", `INSERT INTO holding_quantity_values(id,holding_id,quantity,effective_at,created_at) VALUES(?,?,'1',?,?)`, []any{id, holding, before, before}},
	} {
		t.Run(source.table, func(t *testing.T) {
			if _, err := db.SQL.ExecContext(ctx, source.insert, source.args...); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() {
				if _, err := db.SQL.ExecContext(ctx, "DELETE FROM "+source.table+" WHERE id = ?", id); err != nil {
					t.Error(err)
				}
			})
			for _, tc := range []struct {
				name, effective, created string
				want                     bool
			}{
				{"canonical earlier fact", before, before, true},
				{"same effective second", "2026-10-01T07:30:00.001Z", before, false},
				{"previous local day but later instant", "2026-09-30T23:45:00-08:00", before, false},
				{"offset equal instant", "2026-09-30T23:30:00.900000-08:00", before, false},
				{"old offset can affect projection ordering", "2026-01-01T01:00:00-08:00", before, false},
				{"old variable fraction can affect ordering", "2026-01-01T00:00:00.1Z", before, false},
				{"malformed early timestamp", "0000-invalid", before, false},
				{"early timestamp with an invalid digit", "2026-01-0xT00:00:00.000Z", before, false},
				{"created-time tie breaker with offset", before, "2026-09-30T23:00:00-08:00", false},
			} {
				t.Run(tc.name, func(t *testing.T) {
					if _, err := db.SQL.ExecContext(ctx, "UPDATE "+source.table+" SET effective_at=?, created_at=? WHERE id=?", tc.effective, tc.created, id); err != nil {
						t.Fatal(err)
					}
					got, err := repo.CanAppendRecordedChange(ctx, household.ID, candidate)
					if err != nil || got != tc.want {
						t.Fatalf("CanAppendRecordedChange = %v, %v; want %v", got, err, tc.want)
					}
				})
			}
			if source.table != "activities" {
				// The present snapshot also reads event/replay projections. An old
				// legacy event's sort keys can select the wrong pre-append value.
				for _, kind := range []string{"event", "replay"} {
					if _, err := db.SQL.ExecContext(ctx, "UPDATE "+source.table+" SET projection_kind=?, effective_at='2026-01-01T01:00:00-08:00', created_at=? WHERE id=?", kind, before, id); err != nil {
						t.Fatal(err)
					}
					got, err := repo.CanAppendRecordedChange(ctx, household.ID, candidate)
					if err != nil || got {
						t.Fatalf("CanAppendRecordedChange with legacy %s = %v, %v", kind, got, err)
					}
				}
			}
		})
	}
}
