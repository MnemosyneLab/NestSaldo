package application

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthHistoryFirstDayAndBookLocalCutoff(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	account := overviewAccount(t, s, owner, "Starting cash", "bank_account", "asset", "balance", "CNY", "0")
	origin, err := s.CaptureSyntheticOrigin(ctx, "Pacific/Kiritimati")
	if err != nil {
		t.Fatal(err)
	}
	calendar, err := s.WealthHistoryCalendar(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if calendar.Today != "2026-08-02" || calendar.OriginDate != "2026-08-02" || calendar.LastClosedDate != "2026-08-01" ||
		calendar.DefaultDate != "" || calendar.DefaultFrom != "" || calendar.DefaultTo != "" || calendar.MaxSeriesDays != 31 {
		t.Fatalf("opening date context: %+v", calendar)
	}
	current, err := s.CurrentWealthHistory(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if !current.Left.Current || current.Left.Date != calendar.Today || current.Left.CutoffAt != "2026-08-01T12:00:00Z" ||
		current.Left.CutoffAt != current.CapturedAt || current.Right != nil || current.Change != nil {
		t.Fatalf("opening current capture: %+v", current)
	}
	wantOverviewAmount(t, current.Left.NetWorth, "0")
	accountRow := overviewRow(t, current, account.Account.ID.String())
	if accountRow.AccountID != account.Account.ID.String() || accountRow.Left.Status != "zero" {
		t.Fatalf("opening zero balance must remain inspectable: %+v", accountRow)
	}

	for _, change := range []struct{ effectiveAt, amount string }{
		{"2026-08-02T09:59:59Z", "12.34"},
		{"2026-08-02T10:00:00Z", "6.78"},
	} {
		*now, err = time.Parse(time.RFC3339, change.effectiveAt)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{
			HouseholdID: account.Account.HouseholdID, AccountID: account.Account.ID, Amount: mustMoney(t, change.amount, "CNY"),
			Reason: domain.ReasonOther, EffectiveAt: *now,
		}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := db.SQL.ExecContext(ctx, `PRAGMA query_only=ON`); err != nil {
		t.Fatal(err)
	}
	versionBefore := s.WorkspaceVersion()
	closed, err := s.ReadWealthHistory(ctx, "", "current")
	if err != nil {
		t.Fatal(err)
	}
	if closed.Left.Date != "2026-08-02" || closed.Left.CutoffAt != "2026-08-02T09:59:59.999Z" ||
		closed.Right == nil || !closed.Right.Current || closed.Right.Date != "2026-08-03" ||
		closed.LeftSnapshot != nil || closed.RightSnapshot != nil {
		t.Fatalf("book-local closed vs current capture: %+v", closed)
	}
	wantOverviewAmount(t, closed.Left.NetWorth, "12.34")
	wantOverviewAmount(t, closed.Right.NetWorth, "19.12")
	wantOverviewAmount(t, closed.Change.NetWorth, "6.78")
	concentration := closed.Left.AssetConcentration
	if concentration == nil || concentration.Positive != "12.34" || len(concentration.Leaves) != 1 || concentration.Leaves[0].Account != "Starting cash" {
		t.Fatalf("closed concentration double-counted or borrowed current cash: %+v", concentration)
	}
	next, err := s.ReadWealthHistory(ctx, "2026-08-03", "")
	if err == nil || next.Left.AssetConcentration != nil {
		t.Fatal("accepted the current civil date as a stored close")
	}
	current, err = s.CurrentWealthHistory(ctx)
	if err != nil || !current.Left.Current || current.Left.Date != "2026-08-03" {
		t.Fatalf("current after midnight: %+v %v", current.Left, err)
	}
	wantOverviewAmount(t, current.Left.NetWorth, "19.12")
	if current.Left.AssetConcentration == nil || current.Left.AssetConcentration.Positive != "19.12" {
		t.Fatalf("explicit current selection did not report current cash: %+v", current.Left.AssetConcentration)
	}
	series, err := s.HistoricalOverviewSeries(ctx, "2026-08-02", "2026-08-02")
	if err != nil || len(series.Points) != 1 || !series.Points[0].Available || series.Points[0].ConnectNetWorth {
		t.Fatalf("single closed trend day: %+v %v", series.Points, err)
	}
	wantOverviewAmount(t, series.Points[0].NetWorth, "12.34")
	if s.WorkspaceVersion() != versionBefore {
		t.Fatal("browsing wealth history invalidated workspace previews")
	}
	stored, err := s.repository.ListDailyValuationSnapshots(ctx, origin.HouseholdID, time.Time{}, time.Time{})
	if err != nil || len(stored) != 0 {
		t.Fatalf("browsing created daily snapshots: %+v %v", stored, err)
	}
}

func TestWealthHistoryCalendarSkipsNonexistentClosedEndpoint(t *testing.T) {
	t.Parallel()
	origin := domain.HistoryOrigin{Timezone: "Pacific/Apia", StartedAt: time.Date(2011, 11, 12, 20, 0, 0, 0, time.UTC)}
	calendar, err := wealthHistoryCalendar(origin, time.Date(2011, 12, 30, 10, 0, 0, 0, time.UTC))
	if err != nil {
		t.Fatal(err)
	}
	if calendar.Today != "2011-12-31" || calendar.LastClosedDate != "2011-12-29" ||
		calendar.DefaultDate != "2011-11-30" || calendar.DefaultFrom != "2011-11-29" || calendar.DefaultTo != "2011-12-29" {
		t.Fatalf("date-line transition: %+v", calendar)
	}
}

func TestWealthHistoryStoredRevisionIsDistinctFromCorrectedReplay(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	broker := overviewAccount(t, s, owner, "Broker", "brokerage", "asset", "holdings", "CNY", "")
	instrument, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Quoted holding", Type: "crypto", QuoteCurrency: "CNY", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	holding, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: instrument.ID.String(), Quantity: "2"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualInstrumentQuote(ctx, instrument.ID, "10.125", "2026-08-01", false); err != nil {
		t.Fatal(err)
	}
	origin, err := s.CaptureSyntheticOriginWithCosts(ctx, "UTC", map[domain.HoldingID]string{holding.ID: "10.125"})
	if err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 2)
	if _, appended, err := s.BuildDailyValuationSnapshot(ctx, "2026-08-01"); err != nil || !appended {
		t.Fatalf("save snapshot: appended=%t err=%v", appended, err)
	}
	if err := s.CompleteDailySnapshotRange(ctx, origin.HouseholdID, "2026-08-01"); err != nil {
		t.Fatal(err)
	}
	ready, err := s.ReadWealthHistory(ctx, "2026-08-01", "2026-08-02")
	if err != nil || ready.LeftSnapshot == nil || ready.LeftSnapshot.Revision != 1 || ready.LeftSnapshot.Status != "ready" || ready.RightSnapshot != nil {
		t.Fatalf("stored closed snapshot and unsaved side: %+v %v", ready, err)
	}
	wantOverviewAmount(t, ready.LeftSnapshot.NetWorth, "20.25")
	*now = now.Add(time.Minute)
	if _, err := s.AppendManualInstrumentQuote(ctx, instrument.ID, "12.375", "2026-08-01", false); err != nil {
		t.Fatal(err)
	}
	stateBefore, err := s.repository.DailySnapshotState(ctx, origin.HouseholdID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.SQL.ExecContext(ctx, `PRAGMA query_only=ON`); err != nil {
		t.Fatal(err)
	}
	dirty, err := s.ReadWealthHistory(ctx, "2026-08-01", "")
	if err != nil || dirty.LeftSnapshot == nil || dirty.LeftSnapshot.Status != "needs_rebuild" ||
		dirty.LeftSnapshot.Revision != ready.LeftSnapshot.Revision || dirty.LeftSnapshot.CalculatedAt != ready.LeftSnapshot.CalculatedAt {
		t.Fatalf("dirty stored snapshot: %+v %v", dirty.LeftSnapshot, err)
	}
	wantOverviewAmount(t, dirty.LeftSnapshot.NetWorth, "20.25")
	wantOverviewAmount(t, dirty.Left.NetWorth, "24.75")
	row := overviewRow(t, dirty.HistoricalOverviewResult, broker.Account.ID.String()+":holding:"+holding.ID.String())
	if row.InstrumentID != instrument.ID.String() || row.HoldingID != holding.ID.String() || row.Left.Price == nil {
		t.Fatalf("holding drill-in facts: %+v", row)
	}
	wantOverviewAmount(t, row.Left.Price.Value, "12.375")
	stateAfter, err := s.repository.DailySnapshotState(ctx, origin.HouseholdID)
	if err != nil || !reflect.DeepEqual(stateBefore, stateAfter) {
		t.Fatalf("read changed snapshot state: before=%+v after=%+v err=%v", stateBefore, stateAfter, err)
	}
}
