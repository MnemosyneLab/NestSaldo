package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestFinancialContextAdmissionBeforeAllocation(t *testing.T) {
	db, _, _, _, _ := seedPortfolioRepository(t)
	for _, test := range []struct {
		name, query string
		rows, bytes int
	}{{"rows", `WITH RECURSIVE x(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM x WHERE n<10000) SELECT n FROM x`, 3, 100000}, {"bytes", `SELECT printf('%01000000d',1) AS oversized`, 100, 1024}} {
		t.Run(test.name, func(t *testing.T) {
			tx, err := db.SQL.BeginTx(t.Context(), &sql.TxOptions{ReadOnly: true})
			if err != nil {
				t.Fatal(err)
			}
			defer tx.Rollback()
			q := &contextBudgetQuery{tx: tx, rows: test.rows, bytes: test.bytes}
			rows, err := q.QueryContext(t.Context(), test.query)
			if rows != nil {
				rows.Close()
				t.Fatal("oversized query opened allocation rows")
			}
			var e *domain.Error
			if !errors.As(err, &e) || string(e.Code) != "too_large" {
				t.Fatal(err)
			}
		})
	}
	tx, err := db.SQL.BeginTx(t.Context(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	q := &contextBudgetQuery{tx: tx, rows: 10, bytes: 512}
	var value string
	err = q.QueryRowContext(t.Context(), `SELECT printf('%01000000d',1) AS oversized`).Scan(&value)
	if err == nil || q.err == nil || value != "" {
		t.Fatal("single-row allocation bypassed budget", err, q.err)
	}
}
func TestFinancialContextRepositoryReadSnapshotAndCancellation(t *testing.T) {
	db, repo, _, account, _ := seedPortfolioRepository(t)
	tx, err := db.SQL.BeginTx(t.Context(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	q := &contextBudgetQuery{tx: tx, rows: contextInputRows, bytes: contextInputBytes}
	var name string
	if err = q.QueryRowContext(t.Context(), `SELECT name FROM accounts WHERE id=?`, account.ID.String()).Scan(&name); err != nil {
		t.Fatal(err)
	}
	writer, err := sql.Open("sqlite", db.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer writer.Close()
	if _, err = writer.Exec(`UPDATE accounts SET name='new snapshot name' WHERE id=?`, account.ID.String()); err != nil {
		t.Fatal(err)
	}
	p, err := readPortfolioSnapshotQuery(t.Context(), q, domain.AccountFilter{IncludeArchived: true})
	if err != nil {
		t.Fatal(err)
	}
	if p.Accounts[0].Account.Name != name {
		t.Fatal("escaped read snapshot")
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if _, err = db.SQL.Exec("PRAGMA query_only=ON"); err != nil {
		t.Fatal(err)
	}
	inputs, err := repo.ReadFinancialContextInputs(t.Context(), false, []domain.AccountID{account.ID}, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if inputs.Portfolio.Accounts[0].Account.Name != "new snapshot name" {
		t.Fatal("missed new committed state")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err = repo.ReadFinancialContextInputs(ctx, false, nil, time.Now()); err == nil {
		t.Fatal("cancelled read accepted")
	}
}
func TestFinancialContextRejectsOversizedPersistedText(t *testing.T) {
	db, repo, _, account, _ := seedPortfolioRepository(t)
	if _, err := db.SQL.Exec(`UPDATE accounts SET note=? WHERE id=?`, strings.Repeat("x", contextInputBytes+1), account.ID.String()); err != nil {
		t.Fatal(err)
	}
	_, err := repo.ReadFinancialContextInputs(t.Context(), false, nil, time.Now())
	var e *domain.Error
	if !errors.As(err, &e) || string(e.Code) != "too_large" {
		t.Fatal(err)
	}
}

func BenchmarkFinancialContextInputs(b *testing.B) {
	for _, n := range []int{1000, 10000} {
		b.Run(benchmarkContextName(n), func(b *testing.B) {
			db, err := Open(b.TempDir() + "/bench.db")
			if err != nil {
				b.Fatal(err)
			}
			defer db.Close()
			repo := NewRepository(db)
			if _, err = db.SQL.Exec(`INSERT INTO households(id,singleton_key,name,base_currency,created_at,updated_at) VALUES('00000000-0000-4000-8000-000000000001',1,'Synthetic','USD','2026-09-01T00:00:00Z','2026-09-01T00:00:00Z')`); err != nil {
				b.Fatal(err)
			}
			if _, err := db.SQL.Exec(`INSERT INTO history_origins(id,household_id,timezone,started_at,created_at) VALUES('00000000-0000-4000-8000-000000004001','00000000-0000-4000-8000-000000000001','UTC','2026-09-01T00:00:00Z','2026-09-01T00:00:00Z')`); err != nil {
				b.Fatal(err)
			}
			if _, err = db.SQL.Exec(`WITH RECURSIVE x(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM x WHERE n<?) INSERT INTO instruments(id,household_id,name,instrument_type,quote_currency,quote_source,icon_key,created_at,updated_at) SELECT printf('00000000-0000-4000-8000-%012d',n+1),'00000000-0000-4000-8000-000000000001','Synthetic','crypto','USD','manual','crypto-generic','2026-09-01T00:00:00Z','2026-09-01T00:00:00Z' FROM x`, n); err != nil {
				b.Fatal(err)
			}
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				if _, err = repo.ReadFinancialContextInputs(context.Background(), false, nil, time.Now()); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}
func benchmarkContextName(n int) string {
	if n == 1000 {
		return "1000_instruments"
	}
	return "10000_instruments"
}

func TestFinancialHistoryQuoteCaptureKeepsActualCarryAndSameInstantRevision(t *testing.T) {
	t.Parallel()
	db, _, household, account, instrument := seedPortfolioRepository(t)
	portfolio := domain.PortfolioSnapshot{Household: &household, Holdings: []domain.Holding{{AccountID: account.ID, InstrumentID: instrument.ID}}}
	ctx := t.Context()
	type fact struct {
		quoted, effective, created string
	}
	facts := []fact{
		{"2026-08-01T14:00:00Z", "2026-08-01T14:00:00Z", "2026-08-01T14:00:00Z"},
		// QuotedAt occurs much later than the historical economic instant.
		{"2026-08-30T14:00:00Z", "2026-08-20T06:00:00-07:00", "2026-08-30T14:00:00Z"},
		{"2026-08-24T14:00:00Z", "2026-08-24T14:00:00Z", "2026-08-24T14:00:00Z"},
		// Same effective instant. The normalized CreatedAt order breaks the tie.
		{"2026-08-24T22:00:00Z", "2026-08-24T22:00:00+08:00", "2026-08-24T16:00:00-07:00"},
		{"2026-08-25T23:00:00-07:00", "2026-08-25T23:00:00-07:00", "2026-08-26T06:00:00Z"},
	}
	var priceIDs []domain.InstrumentQuoteID
	var rateIDs []domain.FXQuoteID
	for i, f := range facts {
		pid, fid := domain.NewInstrumentQuoteID(), domain.NewFXQuoteID()
		priceIDs, rateIDs = append(priceIDs, pid), append(rateIDs, fid)
		_, err := db.SQL.ExecContext(ctx, `INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,quoted_at,created_at,value_effective_at) VALUES(?,?,'12.34567890','USD','manual','manual',?,?,?)`, pid, instrument.ID, f.quoted, f.created, f.effective)
		if err != nil {
			t.Fatal(err)
		}
		base, native := "USD", "CNY"
		if i%2 == 0 {
			base, native = native, base
		}
		_, err = db.SQL.ExecContext(ctx, `INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at,value_effective_at) VALUES(?,?,?,?,'7.234567','manual','manual',?,?,?)`, fid, household.ID, base, native, f.quoted, f.created, f.effective)
		if err != nil {
			t.Fatal(err)
		}
	}
	read := domain.FinancialHistoryRead{FirstDate: "2026-08-23", LastDate: "2026-08-25", FirstClose: time.Date(2026, 8, 23, 23, 59, 59, 999000000, time.UTC), LastClose: time.Date(2026, 8, 25, 23, 59, 59, 999000000, time.UTC)}
	for _, mode := range []struct {
		name   string
		verify bool
		want   []int
	}{{"endpoints", false, []int{1, 3}}, {"daily replay", true, []int{1, 2, 3}}} {
		t.Run(mode.name, func(t *testing.T) {
			read.VerifySnapshots = mode.verify
			prices, rates, err := loadFinancialHistoryQuotes(ctx, db.SQL, portfolio, []domain.AccountID{account.ID}, read)
			if err != nil {
				t.Fatal(err)
			}
			if len(prices) != len(mode.want) || len(rates) != len(mode.want) {
				t.Fatalf("wrong number of hydrated candidates: prices=%d rates=%d", len(prices), len(rates))
			}
			seenPrices, seenRates := map[domain.InstrumentQuoteID]bool{}, map[domain.FXQuoteID]bool{}
			for _, quote := range prices {
				seenPrices[quote.ID] = true
			}
			for _, quote := range rates {
				seenRates[quote.ID] = true
			}
			for _, i := range mode.want {
				if !seenPrices[priceIDs[i]] || !seenRates[rateIDs[i]] {
					t.Fatalf("missing expected price or FX row at fixture index %d", i)
				}
			}
		})
	}
}
