package application

import (
	"errors"
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportsClockRollbackKeepsFormalVersionsOutOfPreviews(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, clock := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000").Account
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	*clock = time.Date(2026, 11, 2, 0, 0, 0, 0, time.UTC)
	if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: bank.HouseholdID, AccountID: bank.ID, Amount: mustMoney(t, "100", "CNY"),
		Reason: domain.ReasonIncome, EffectiveAt: time.Date(2026, 10, 31, 14, 0, 0, 0, time.UTC),
	}); err != nil {
		t.Fatal(err)
	}
	const sunday = "week/2026-10-25/2026-10-31/sunday"
	publishFreshnessReport(t, s, freshnessAugust, 1, "1000")
	original := publishFreshnessReport(t, s, freshnessOctober, 1, "1100")
	publishFreshnessReport(t, s, sunday, 1, "1100")
	list := func() map[string]WealthReportRow {
		t.Helper()
		result, err := s.ListWealthReports(ctx, "monday")
		if err != nil {
			t.Fatal(err)
		}
		rows := make(map[string]WealthReportRow)
		for _, row := range result.Rows {
			rows[row.Period.ID] = row
		}
		if rows[freshnessAugust].Version != 1 {
			t.Fatal("earlier closed report disappeared")
		}
		return rows
	}

	// Both October and the retained Sunday week are still open in Singapore.
	closeAt := time.Date(2026, 10, 31, 16, 0, 0, 0, time.UTC)
	*clock = closeAt.Add(-time.Second)
	rows := list()
	oct := rows[freshnessOctober]
	if !oct.Period.Preview || oct.Period.To != "2026-10-30" || oct.Version != 0 ||
		oct.GeneratedAt != "" || oct.Closing != nil || oct.Change != nil || oct.Stale {
		t.Fatalf("formal summary on an open calendar row: %+v", oct)
	}
	if _, ok := rows[sunday]; ok {
		t.Fatal("an open week from another week-start preference was listed")
	}
	for _, id := range []string{freshnessOctober, sunday} {
		for _, version := range []int{0, 1} {
			_, err := s.ReadWealthReport(ctx, id, version)
			var problem *domain.Error
			if !errors.As(err, &problem) || problem.Code != domain.ErrNotFound {
				t.Errorf("open period %q exposed archived version %d: %v", id, version, err)
			}
		}
		if _, err := s.CompareWealthReports(ctx, id, 1, 0); err == nil {
			t.Errorf("compared a reopened report %s", id)
		}
	}
	preview, err := s.GenerateWealthReport(ctx, freshnessOctober, true)
	if err != nil || preview.Version != 0 || preview.Balances.Household.Closing.NetWorth.Amount != "1000" {
		t.Fatal("preview must exclude the final day's income", err)
	}

	*clock = time.Date(2026, 9, 30, 0, 0, 0, 0, time.UTC)
	rows = list()
	for _, id := range []string{freshnessOctober, sunday} {
		if _, ok := rows[id]; ok {
			t.Fatal("future report visible", id)
		}
		if _, err := s.ReadWealthReport(ctx, id, 0); err == nil {
			t.Fatal("future report readable", id)
		}
	}

	*clock = time.Date(2026, 7, 31, 15, 59, 59, 0, time.UTC)
	empty, err := s.ListWealthReports(ctx, "monday")
	if err != nil || empty.OriginDate != "2026-08-01" || empty.Today != "2026-07-31" || empty.Rows == nil || len(empty.Rows) != 0 {
		t.Fatal("expected an empty calendar before the ledger started", empty, err)
	}

	*clock = closeAt
	rows = list()
	for _, id := range []string{freshnessOctober, sunday} {
		row := rows[id]
		if row.Version != 1 || row.Period.Preview || row.Closing == nil || row.Closing.Amount != "1100" {
			t.Fatal("closed archive did not reappear", id, row)
		}
	}
	restored, err := s.ReadWealthReport(ctx, freshnessOctober, 0)
	if err != nil || restored.GeneratedAt != original.GeneratedAt || !reflect.DeepEqual(restored.WealthReportContent, original.WealthReportContent) {
		t.Fatal("preview changed the original version", err)
	}
	if _, err := s.ReadWealthReport(ctx, sunday, 1); err != nil {
		t.Fatal("explicit version did not reappear at the local midnight", err)
	}
}
