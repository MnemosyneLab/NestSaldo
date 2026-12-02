package qaoverview

import (
	"path/filepath"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture"
)

func TestOverviewRemediationParity(t *testing.T) {
	now := time.Date(2026, 12, 1, 18, 0, 0, 0, time.UTC)
	ctx := t.Context()
	evidence, err := Seed(ctx, filepath.Join(t.TempDir(), "ledger"), "maintenance-manual", now)
	if err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.Open(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := testfixture.NewService(testfixture.Repository(db))
	testfixture.SetClock(app, func() time.Time { return now })
	service := portfolio.NewService(app)

	read := func() portfolio.OverviewDTO {
		result, err := service.Overview(ctx, account.AccountFilterRequest{})
		if err != nil {
			t.Fatal(err)
		}
		return result
	}
	checkPending := func(value portfolio.OverviewDTO, assets, subtotal string, missing int) {
		t.Helper()
		net := value.DisplayValuation.NetWorth
		if value.Complete || value.Currency != "CNY" || value.AccountCount != 5 ||
			value.Assets != assets || value.Liabilities != "5" || value.NetWorth != subtotal ||
			net.Total != nil || net.KnownSubtotal == nil || net.KnownSubtotal.Amount != subtotal ||
			len(value.MissingInputs) != missing || value.AssetComposition.ZeroCount != 1 || value.AssetComposition.MissingCount != missing {
			t.Fatalf("incorrect known subtotal or completeness: %+v", value)
		}
	}
	before := read()
	checkPending(before, "120", "115", 2)
	want := map[string]string{"stock/Broker A": "60", "cash/Broker A": "40", "cash/Bank B": "20"}
	ids := map[string]bool{}
	for _, path := range before.AssetComposition.Paths {
		if path.AccountName != "Savings" || path.AccountID == "" || path.InstitutionID == "" ||
			want[path.AssetClass+"/"+path.InstitutionName] != path.Amount {
			t.Fatalf("unexpected asset composition path: %+v", path)
		}
		ids[path.AccountID] = true
	}
	if len(ids) != 2 || len(before.AssetComposition.Paths) != 3 ||
		before.ValuationReadDate != "2026-12-01" || before.PriceReferenceDates.Newest != "2026-11-30" ||
		before.FXReferenceDates.Newest != "2026-11-29" {
		t.Fatalf("two Savings IDs or independent valuation dates were lost: %+v", before)
	}
	var target domain.InstrumentID
	for _, input := range before.MissingInputs {
		if input.Kind == "instrument_price" && input.InstrumentName == "Synthetic equity without a quote" && ids[input.AccountID] && input.InstrumentID != nil {
			target, err = domain.ParseInstrumentID(*input.InstrumentID)
			if err != nil {
				t.Fatal(err)
			}
		}
	}
	if target == "" {
		t.Fatal("expected real price and brokerage target IDs")
	}
	if _, err := app.AppendManualInstrumentQuote(ctx, target, "7.1256", "2026-11-30", false); err != nil {
		t.Fatal(err)
	}
	midway := read()
	checkPending(midway, "127.1256", "122.1256", 1)
	if miss := midway.MissingInputs[0]; miss.Kind != "fx_rate" || miss.AccountName != "Foreign cash" ||
		miss.BaseCurrency != "CNY" || miss.QuoteCurrency != "EUR" {
		t.Fatalf("the directional FX gap must survive price correction: %+v", miss)
	}
	if _, err := app.AppendManualFXQuote(ctx, "EUR", "CNY", "8.1234", "2026-11-19"); err != nil {
		t.Fatal(err)
	}
	after := read()
	total := after.DisplayValuation.NetWorth.Total
	if !after.Complete || total == nil || total.Amount != "284.5936" ||
		after.Assets != "289.5936" || after.Liabilities != "5" || len(after.MissingInputs) != 0 ||
		after.AssetComposition.ZeroCount != 1 || after.AssetComposition.MissingCount != 0 {
		t.Fatalf("manual repairs did not produce exact totals: %+v", after)
	}
	rebuilt, err := app.RebuildHistoricalSnapshots(ctx, "2026-11-19", "2026-11-30")
	if err != nil || rebuilt != 1 {
		t.Fatalf("expected one revised close across the 12-day invalidated interval, rebuilt=%d err=%v", rebuilt, err)
	}
	trend, err := service.NetWorthTrend(application.WithReadOnlyTrend(ctx), "30d")
	if err != nil {
		t.Fatal(err)
	}
	if len(trend.Points) != 13 {
		t.Fatalf("expected 12 closed book days and one live point, got %d", len(trend.Points))
	}
	t.Logf("CNY net worth %s known → %s known → %s exact; %d historical revision", before.NetWorth, midway.NetWorth, after.NetWorth, rebuilt)
	closed, live := trend.Points[11], trend.Points[12]
	if closed.Current || closed.LocalDate != "2026-11-30" || closed.NetWorth == nil || closed.NetWorth.Amount != "284.5936" ||
		!live.Current || live.LocalDate != "2026-12-01" || live.NetWorth == nil || live.NetWorth.Amount != "284.5936" {
		t.Fatalf("corrected closed date and live projection are distinct: closed=%+v live=%+v", closed, live)
	}
}
