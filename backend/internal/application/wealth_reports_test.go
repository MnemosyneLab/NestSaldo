package application

import (
	"context"
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportsRegenerateAfterBackfill(t *testing.T) {
	ctx := t.Context()
	s, _, owner, clock := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "5000")
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	*clock = time.Date(2027, 1, 2, 6, 0, 0, 0, time.UTC)
	august := "month/2026-08-01/2026-08-31/"
	september := "month/2026-09-01/2026-09-30/"
	week := "week/2026-08-10/2026-08-16/monday"
	quarter := "quarter/2026-07-01/2026-09-30/"
	year := "year/2026-01-01/2026-12-31/"
	generate := func(id string) WealthReportDetail {
		t.Helper()
		report, err := s.GenerateWealthReport(ctx, id, false)
		if err != nil {
			t.Fatal(id, err)
		}
		if report.Stale || report.Period.ID != id {
			t.Fatal(report.Period, report.Stale)
		}
		return report
	}
	for _, id := range []string{year, quarter, week, august, september} {
		result := generate(id)
		if result.Version != 1 || !result.Changed || result.Balances.Household.Closing.NetWorth.Amount != "5000" {
			t.Fatal(id, result.Version, result.Balances.Household.Closing)
		}
		if (id == quarter || id == year) && result.Period.From != "2026-08-01" {
			t.Fatal(result.Period)
		}
	}
	original := generate(september)
	if original.Version != 1 || original.Changed {
		t.Fatal("unchanged report was republished")
	}
	if _, err = s.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: origin.HouseholdID, AccountID: bank.Account.ID, Amount: mustMoney(t, "10000", "CNY"), Reason: domain.ReasonIncome, EffectiveAt: time.Date(2026, 8, 15, 7, 0, 0, 0, time.UTC)}); err != nil {
		t.Fatal(err)
	}
	// A different screen can repair the complete historical range first.
	if _, err = s.AssetChange(ctx, WealthReportPeriod{From: "2026-08-01", To: "2026-09-30"}.query()); err != nil {
		t.Fatal(err)
	}
	checkIndex := func(except string) {
		t.Helper()
		list, err := s.ListWealthReports(ctx, "sunday")
		if err != nil {
			t.Fatal(err)
		}
		count := 0
		for _, row := range list.Rows {
			if row.Version == 0 {
				continue
			}
			count++
			if row.Stale == (row.Period.ID == except) {
				t.Fatal("invalid freshness", row)
			}
			if row.Period.ID == week && row.Period.WeekStart != "monday" {
				t.Fatal(row.Period)
			}
		}
		if count != 5 {
			t.Fatal("retained series count", count)
		}
	}
	checkIndex("")
	second := generate(august)
	if second.Version != 2 || !second.Changed || second.Analysis.Income == nil || second.Analysis.Income.Amount != "10000" || second.Balances.Household.Change.NetWorth.Amount != "10000" {
		t.Fatal(second.Analysis, second.Balances.Household.Change)
	}
	checkIndex(august)
	later := generate(september)
	if later.Version != 2 || later.Balances.Household.Opening.NetWorth.Amount != "15000" || later.Balances.Household.Change.NetWorth.Amount != "0" || later.Balances.Currencies[0].Closing.NetWorth.Amount != "15000" {
		t.Fatal(later.Version, later.Balances.Household.Opening)
	}
	prior, err := s.ReadWealthReport(ctx, september, 1)
	if err != nil || !reflect.DeepEqual(prior.WealthReportContent, original.WealthReportContent) {
		t.Fatal("original version changed", err)
	}
	for _, r := range []WealthReportDetail{prior, later} {
		if len(r.Allocations) != 2 || !r.Allocations[0].Household || r.Allocations[1].Household {
			t.Fatal("expected household and original CNY allocations")
		}
		for _, a := range r.Allocations {
			if a.Opening != r.Balances.Household.Opening.Assets || len(a.Classes) != 1 ||
				a.Classes[0].Closing != r.Balances.Household.Closing.Assets || a.Classes[0].Change.Amount != "0" {
				t.Fatal("allocation does not match the archived balance sheet", r.Version, a)
			}
		}
	}
	for _, id := range []string{year, quarter, week} {
		r := generate(id)
		if r.Version != 2 || r.Balances.Household.Closing.NetWorth.Amount != "15000" {
			t.Fatal(id, r.Version, r.Balances.Household.Closing)
		}
		if id == year {
			if r.Events == nil || len(r.Events.Milestones) != 1 || r.Events.Milestones[0].Kind != "net_threshold" ||
				r.Events.Milestones[0].After.Date != "2026-08-15" || r.Events.Milestones[0].Threshold.Amount != "10000" {
				t.Fatal("backfill did not create the annual threshold crossing", r.Events)
			}
			before, err := s.ReadWealthReport(ctx, year, 1)
			if err != nil || before.Events != nil {
				t.Fatal("milestone leaked into the old report", before.Events, err)
			}
		}
	}
	latest, err := s.ReadWealthReport(ctx, september, 0)
	if err != nil || latest.Version != 2 || latest.Stale || !reflect.DeepEqual(latest.Versions, []int{2, 1}) {
		t.Fatal(latest.Version, latest.Stale, latest.Versions, err)
	}
}

func TestWealthReportsPreviewNeverPublishes(t *testing.T) {
	ctx := t.Context()
	s, _, owner, clock := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	id := "month/2026-08-01/2026-08-31/"
	if _, err := s.GenerateWealthReport(ctx, id, true); err == nil {
		t.Fatal("no closed day")
	}
	for i := 1; i <= 3; i++ {
		*clock = clock.AddDate(0, 0, 1)
		preview, err := s.GenerateWealthReport(ctx, id, true)
		if err != nil || !preview.Period.Preview || preview.Version != 0 || len(preview.Versions) != 0 || len(preview.Balances.Household.Trend) != i {
			t.Fatal(preview.Period, err)
		}
	}
	if _, err := s.GenerateWealthReport(ctx, id, false); err == nil {
		t.Fatal("published a preview")
	}
	*clock = time.Date(2026, 9, 1, 0, 0, 0, 0, time.UTC)
	if _, err := s.GenerateWealthReport(ctx, id, true); err == nil {
		t.Fatal("implicit publication across midnight")
	}
	if _, err := s.ReadWealthReport(ctx, id, 0); err == nil {
		t.Fatal("preview persisted")
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := s.GenerateWealthReport(cancelled, id, false); err == nil {
		t.Fatal("cancelled generation succeeded")
	}
	result, err := s.GenerateWealthReport(ctx, id, false)
	if err != nil || result.Version != 1 || !result.Changed || result.Period.To != "2026-08-31" {
		t.Fatal(result.Period, err)
	}
}
