package sqlite

import (
	"context"
	"fmt"
	"slices"
	"testing"
)

func TestCurrentQuoteCandidatePartitionsAndTies(t *testing.T) {
	db, _, household, _, instrument := seedPortfolioRepository(t)
	ctx := context.Background()
	const stamp = "2026-08-23T12:00:00.000Z"
	id := func(n int) string { return fmt.Sprintf("00000000-0000-4000-8000-%012d", n) }
	exec := func(t *testing.T, stmt string, args ...any) {
		t.Helper()
		if _, err := db.SQL.ExecContext(ctx, stmt, args...); err != nil {
			t.Fatal(err)
		}
	}
	exec(t, "INSERT INTO agent_quote_batches VALUES('batch',?,'hash',?)", household.ID.String(), stamp)
	withdraw := func(t *testing.T, target string, n int) {
		exec(t, `INSERT INTO agent_quote_records(id,request_key,household_id,target_type,operation,target_quote_id,source_title,source_url,created_at)
			VALUES(?,'batch',?,?,'retract',?,'synthetic','',?)`, id(n+100), household.ID.String(), target, id(n), stamp)
	}

	t.Run("FX direction, normalized provider, effective date and final tie", func(t *testing.T) {
		add := func(n int, base, quote, provider, kind, date string) {
			exec(t, `INSERT INTO fx_quotes(id,household_id,base_currency,quote_currency,rate,source_kind,source_key,quoted_at,created_at,observation_kind,effective_date)
				VALUES(?,?,?,?,'1','provider',?,?,?,?,?)`, id(n), household.ID.String(), base, quote, provider, stamp, stamp, kind, date)
		}
		add(1, "USD", "CNY", "primary", "daily_reference", "2026-08-23")
		add(2, "CNY", "USD", " PRIMARY ", "daily_reference", "2026-08-23")
		add(3, "CNY", "USD", "primary", "daily_reference", "2026-08-22")
		add(4, "CNY", "USD", "primary", "daily_reference", "2026-08-24")
		add(5, "USD", "CNY", "primary", "latest", "")
		add(6, "USD", "CNY", "secondary", "daily_reference", "2026-08-23")
		withdraw(t, "fx", 4)
		quotes, err := listLatestFXQuotesQuery(ctx, db.SQL, household.ID)
		if err != nil {
			t.Fatal(err)
		}
		var got []string
		for _, quote := range quotes {
			got = append(got, quote.ID.String())
		}
		if !slices.Equal(got, []string{id(6), id(5), id(2)}) {
			t.Fatalf("ordered FX candidates = %v", got)
		}
	})

	t.Run("one winner per converted observation plus daily and realtime", func(t *testing.T) {
		add := func(n, revision int, kind, date, evidence string) {
			exec(t, `INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,quoted_at,created_at,observation_kind,effective_date,revision,conversion_json)
				VALUES(?,?,'10','USD','provider','primary',?,?,?,?,?,?)`, id(n), instrument.ID.String(), stamp, stamp, kind, date, revision, evidence)
		}
		const first = `{"policy":"metal_usd_troy_ounce_v1","rawQuotedAt":"2026-08-21T12:00:00Z"}`
		const second = `{"policy":"metal_usd_troy_ounce_v1","rawQuotedAt":"2026-08-22T12:00:00Z"}`
		add(11, 1, "realtime", "", first)
		add(12, 2, "realtime", "", first)
		add(13, 2, "realtime", "", first)
		add(14, 1, "realtime", "", second)
		add(15, 1, "close", "2026-08-23", first)
		add(16, 1, "realtime", "", "invalid JSON")
		add(17, 3, "realtime", "", first)
		withdraw(t, "instrument", 17)
		quotes, err := listInstrumentQuotesQuery(ctx, db.SQL, household.ID)
		if err != nil {
			t.Fatal(err)
		}
		var got []string
		for _, quote := range quotes {
			got = append(got, quote.ID.String())
		}
		if !slices.Equal(got, []string{id(16), id(15), id(14), id(13)}) {
			t.Fatalf("ordered instrument candidates = %v", got)
		}
	})
}
