package mcpserver

import (
	"errors"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/google/uuid"
)

func TestPeriodHTTPFrozenAfterExternalLedgerWrite(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	path := filepath.Join(t.TempDir(), "synthetic.db")
	db, err := sqlite.Open(path)
	checkAnalysisHTTP(t, err)
	defer db.Close()
	app := application.NewService(sqlite.NewRepository(db))
	now := time.Date(2025, 3, 1, 12, 0, 0, 0, time.UTC)
	app.SetClock(func() time.Time { return now })
	checkAnalysisHTTP(t, app.CompleteOnboarding(ctx, application.OnboardingInput{HouseholdName: "Synthetic version fence", BaseCurrency: "USD", MemberNames: []string{"Synthetic owner"}, Timezone: "UTC", HistoryStartDate: "2025-03-01"}))
	members, err := app.ListMembers(ctx, false)
	checkAnalysisHTTP(t, err)
	account, err := app.CreateAccount(ctx, application.AccountInput{Name: "Synthetic cash", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "0", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{members[0].ID}})
	checkAnalysisHTTP(t, err)
	now = now.AddDate(0, 0, 7)
	money, err := domain.ParseMoney("10.1234", "USD")
	checkAnalysisHTTP(t, err)
	command := domain.MoneyAddedInput{HouseholdID: account.Account.HouseholdID, AccountID: account.Account.ID, Amount: money, Reason: domain.ReasonIncome, EffectiveAt: now.AddDate(0, 0, -4)}
	_, err = app.RecordChange(ctx, command)
	checkAnalysisHTTP(t, err)
	s := New(app, t.TempDir(), nil)
	t.Cleanup(s.Close)
	client, _ := connectPayloadProfile(t, s, false)
	args := AnalyzePeriodInput{Limit: 1, Query: PeriodAnalysisQuery{From: "2025-03-02", To: "2025-03-06", Valuation: "native"}}
	// A read-only comparison does not consume a pending preview. Period
	// analysis retains its existing write permit even on a covered range.
	_, pending, err := app.PreviewChangeGuarded(ctx, command)
	checkAnalysisHTTP(t, err)
	scaleCapture(t, client, "compare_financial_context", map[string]any{"leftAsOf": "2025-03-01", "rightAsOf": "2025-03-06"})
	_, afterCompare, err := app.PreviewChangeGuarded(ctx, command)
	checkAnalysisHTTP(t, err)
	if afterCompare != pending {
		t.Fatal("value comparison invalidated the pending preview")
	}
	countSnapshots := func() int {
		var count int
		checkAnalysisHTTP(t, db.SQL.QueryRow(`SELECT count(*) FROM daily_valuation_snapshots`).Scan(&count))
		return count
	}
	assertStale := func(token string) {
		t.Helper()
		_, err := app.RecordChangeGuarded(ctx, command, uuid.NewString(), strings.Repeat("a", 64), token)
		var problem *domain.Error
		if !errors.As(err, &problem) || problem.Code != domain.ErrStalePreview {
			t.Fatalf("preview from before period capture should be stale, got %v", err)
		}
	}
	initialSnapshots := countSnapshots()
	before := scaleCapture(t, client, "analyze_period", args)
	coveredSnapshots := countSnapshots()
	if coveredSnapshots <= initialSnapshots {
		t.Fatal("period did not exercise snapshot maintenance")
	}
	assertStale(pending)
	_, pending, err = app.PreviewChangeGuarded(ctx, command)
	checkAnalysisHTTP(t, err)
	scaleCapture(t, client, "analyze_period", args)
	if countSnapshots() != coveredSnapshots {
		t.Fatal("read with sufficient coverage wrote a new snapshot")
	}
	assertStale(pending)

	returns := before["sections"].(map[string]any)["investmentReturns/points"].(map[string]any)
	cursor := returns["page"].(map[string]any)["nextCursor"].(string)
	pageArgs := ReadPageInput{Cursor: cursor, Limit: 2}
	oldPage := scaleCapture(t, client, "get_read_page", pageArgs)
	itemArgs := ReadItemInput{CaptureID: before["captureId"].(string), Section: "assetDrivers", ID: "income"}
	oldItem := scaleCapture(t, client, "get_read_item", itemArgs)

	// Write through another SQLite connection and application coordinator.
	// The first process's in-memory analysis generation does not advance.
	writer, err := sqlite.OpenExisting(path)
	checkAnalysisHTTP(t, err)
	defer writer.Close()
	other := application.NewService(sqlite.NewRepository(writer))
	other.SetClock(func() time.Time { return now })
	command.EffectiveAt = command.EffectiveAt.Add(time.Hour)
	_, err = other.RecordChange(ctx, command)
	checkAnalysisHTTP(t, err)

	fresh := scaleCapture(t, client, "analyze_period", args)
	if before["captureId"] == fresh["captureId"] {
		t.Fatal("fresh period reused the old capture ID")
	}
	if got := scaleCapture(t, client, "get_read_page", pageArgs); !reflect.DeepEqual(oldPage, got) {
		t.Fatal("old cursor changed")
	}
	if got := scaleCapture(t, client, "get_read_item", itemArgs); !reflect.DeepEqual(oldItem, got) {
		t.Fatal("old driver detail changed")
	}
	itemArgs.CaptureID = fresh["captureId"].(string)
	freshItem := scaleCapture(t, client, "get_read_item", itemArgs)
	amount := func(value map[string]any) any {
		rows := value["sections"].(map[string]any)["assetDrivers/income/byAccount"].(map[string]any)["items"].([]any)
		return rows[0].(map[string]any)["amount"].(map[string]any)["amount"]
	}
	if got := amount(oldItem); got != "10.1234" {
		t.Fatalf("old income = %v", got)
	}
	if got := amount(freshItem); got != "20.2468" {
		t.Fatalf("new income = %v", got)
	}
}
