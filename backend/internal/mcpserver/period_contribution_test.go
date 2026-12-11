package mcpserver

import (
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
)

func TestPeriodThenContributionsHTTPReusesVersionedInvestmentResult(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	path := filepath.Join(t.TempDir(), "synthetic.db")
	db, err := sqlite.Open(path)
	checkAnalysisHTTP(t, err)
	defer db.Close()
	app := application.NewService(sqlite.NewRepository(db))
	now := time.Date(2025, 3, 1, 12, 0, 0, 0, time.UTC)
	app.SetClock(func() time.Time { return now })
	checkAnalysisHTTP(t, app.CompleteOnboarding(ctx, application.OnboardingInput{HouseholdName: "Synthetic contribution version fence", BaseCurrency: "USD", MemberNames: []string{"Synthetic owner"}, Timezone: "UTC", HistoryStartDate: "2025-03-01"}))
	members, err := app.ListMembers(ctx, false)
	checkAnalysisHTTP(t, err)
	broker, err := app.CreateAccount(ctx, application.AccountInput{Name: "Synthetic broker", AccountType: "brokerage", BalanceSheetRole: "asset", TrackingMode: "holdings", DefaultCurrency: "USD", IncludeInNetWorth: true, IncludeInPortfolio: true, OwnerIDs: []domain.MemberID{members[0].ID}})
	checkAnalysisHTTP(t, err)
	createHolding := func(name string) domain.InstrumentID {
		t.Helper()
		instrument, err := app.CreateInstrument(ctx, application.InstrumentInput{Name: name, Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual"})
		checkAnalysisHTTP(t, err)
		_, err = app.CreateHolding(ctx, application.HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: instrument.ID.String(), Quantity: "1", UnitCost: "10"})
		checkAnalysisHTTP(t, err)
		return instrument.ID
	}
	primary, secondary := createHolding("Synthetic first"), createHolding("Synthetic second")
	now = now.AddDate(0, 0, 7)
	query := PeriodAnalysisQuery{From: "2025-03-02", To: "2025-03-06", Valuation: "native"}
	writeQuote := func(service *application.Service, id domain.InstrumentID, price, day string) {
		t.Helper()
		_, err := service.AppendManualInstrumentQuote(ctx, id, price, day, false)
		checkAnalysisHTTP(t, err)
	}
	writeQuote(app, primary, "10", "2025-03-01")
	writeQuote(app, secondary, "10", "2025-03-01")
	writeQuote(app, primary, "20", query.To)
	writeQuote(app, secondary, "13", query.To)

	counter := enableAnalysisHTTPCounts(t, db)
	server := New(app, t.TempDir(), nil)
	t.Cleanup(server.Close)
	client, _ := connectPayloadProfile(t, server, false)
	period := scaleCapture(t, client, "analyze_period", AnalyzePeriodInput{Query: query})
	args := ListContributionsInput{Query: query, ReturnType: "total_return", GroupBy: "instrument", Limit: 1}
	listWithVersionCheckOnly := func() map[string]any {
		t.Helper()
		queries, rows := counter.queries.Load(), counter.rows.Load()
		capture := scaleCapture(t, client, "list_contributions", args)
		if q, n := counter.queries.Load()-queries, counter.rows.Load()-rows; q != 1 || n != 1 {
			t.Fatalf("wanted only one single-row SQLite version check, got %d queries / %d rows", q, n)
		}
		return capture
	}
	firstRow := func(capture map[string]any) map[string]any {
		return capture["sections"].(map[string]any)["rows"].(map[string]any)["items"].([]any)[0].(map[string]any)
	}
	assertAmount := func(capture map[string]any, want string) {
		t.Helper()
		row := firstRow(capture)
		amount, _ := row["amount"].(map[string]any)
		if row["key"] != primary.String() || amount["amount"] != want || amount["currency"] != "USD" {
			t.Fatalf("wanted %s USD for the first holding, got %+v", want, row)
		}
	}
	before := listWithVersionCheckOnly()
	assertAmount(before, "10")
	periodItem := ReadItemInput{CaptureID: period["captureId"].(string), Section: "returnDays", ID: query.To}
	contributionItem := ReadItemInput{CaptureID: before["captureId"].(string), Section: "rows", ID: primary.String()}
	contributionPage := ReadPageInput{Cursor: before["sections"].(map[string]any)["rows"].(map[string]any)["page"].(map[string]any)["nextCursor"].(string)}
	frozenReads := func() []map[string]any {
		t.Helper()
		queries := counter.queries.Load()
		result := []map[string]any{
			scaleCapture(t, client, "get_read_item", periodItem),
			scaleCapture(t, client, "get_read_item", contributionItem),
			scaleCapture(t, client, "get_read_page", contributionPage),
		}
		if counter.queries.Load() != queries {
			t.Fatal("frozen period or contribution reads issued SQL")
		}
		return result
	}
	frozen := frozenReads()

	// This writer commits independently of the server's application generation.
	writer, err := sqlite.OpenExisting(path)
	checkAnalysisHTTP(t, err)
	defer writer.Close()
	other := application.NewService(sqlite.NewRepository(writer))
	other.SetClock(func() time.Time { return now })
	writeQuote(other, primary, "22", query.To)
	queries := counter.queries.Load()
	assertAmount(scaleCapture(t, client, "list_contributions", args), "12")
	if counter.queries.Load()-queries <= 1 {
		t.Fatal("post-write contribution did not reload the investment inputs")
	}
	assertAmount(listWithVersionCheckOnly(), "12")

	// The contribution-only result obtained after the first write is versioned too.
	writeQuote(other, primary, "25", query.To)
	assertAmount(scaleCapture(t, client, "list_contributions", args), "15")
	if !reflect.DeepEqual(frozen, frozenReads()) {
		t.Fatal("an external write changed a frozen period or contribution response")
	}
}
