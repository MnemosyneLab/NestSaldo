package qaoverview

import (
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analysis"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
)

func TestActivityScrollFixtureHasAnAnchorBeyondTwoFullPages(t *testing.T) {
	ctx := t.Context()
	now := time.Date(2026, 12, 7, 12, 0, 0, 0, time.UTC)
	evidence, err := Seed(ctx, filepath.Join(t.TempDir(), "ledger"), "activity-scroll", now)
	if err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.OpenReadOnlyForVerify(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	service := history.NewService(application.NewService(sqlite.NewRepository(db)))
	query := history.ActivityQueryRequest{Limit: 100}
	records := []wire.ActivityDTO{}
	for {
		page, err := service.ListActivityPage(ctx, query)
		if err != nil {
			t.Fatal(err)
		}
		records = append(records, page.Activities...)
		if !page.HasMore {
			break
		}
		query.AfterEffectiveAt, query.AfterCreatedAt, query.AfterID = page.Next.EffectiveAt, page.Next.CreatedAt, page.Next.ID
	}
	if len(records) != 240 || records[224].Note == nil || !strings.HasPrefix(*records[224].Note, "Synthetic scroll deposit 211") {
		t.Fatalf("expected 240 activities with deposit 211 at record 225, got %d records", len(records))
	}
}

func TestLedgerLiabilityFixturePreservesArchivedActivityAndCashInFacet(t *testing.T) {
	now := time.Date(2026, 12, 7, 12, 0, 0, 0, time.UTC)
	ctx := t.Context()
	evidence, err := Seed(ctx, filepath.Join(t.TempDir(), "ledger"), "ledger-liability", now)
	if err != nil {
		t.Fatal(err)
	}
	cardIndex := slices.IndexFunc(evidence.Overview.AccountLabels, func(label portfolio.OverviewNamedDTO) bool {
		return label.Name == "QA Archived"
	})
	if cardIndex < 0 {
		t.Fatal("archived card missing from Overview labels")
	}
	card := evidence.Overview.AccountLabels[cardIndex]
	if card.BalanceSheetRole != "liability" || card.AccountType != "credit_card" {
		t.Fatalf("missing native Overview account context: %+v", card)
	}
	db, err := sqlite.OpenReadOnlyForVerify(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := application.NewService(sqlite.NewRepository(db))
	app.SetClock(func() time.Time { return now })
	overview, err := portfolio.NewService(app).Overview(ctx, account.AccountFilterRequest{})
	if err != nil || slices.ContainsFunc(overview.AccountLabels, func(label portfolio.OverviewNamedDTO) bool {
		return label.AccountType != ""
	}) {
		t.Fatalf("shared Overview should keep its existing account labels: %+v, %v", overview.AccountLabels, err)
	}
	ledger := history.NewService(app)
	options, err := ledger.LedgerOptions(ctx)
	if err != nil || !slices.ContainsFunc(options.Accounts, func(record wire.AccountRecordDTO) bool {
		return record.Account.ID == card.ID && record.Account.ArchivedAt != nil && record.Account.BalanceSheetRole == "liability"
	}) {
		t.Fatalf("Ledger options should resolve the archived liability: %v", err)
	}
	page, err := ledger.ListActivityPage(ctx, history.ActivityQueryRequest{AccountID: &card.ID, Kinds: []string{"cash_in"}})
	if err != nil || len(page.Activities) != 1 {
		t.Fatalf("legacy reconciliation missing from the cash-in facet: %+v, %v", page, err)
	}
	detail, err := ledger.LedgerDetail(ctx, page.Activities[0].ID)
	if err != nil || detail.Kind != "cash_in" || detail.Reason != "reconciliation" ||
		len(detail.Effects) != 1 || len(detail.Resulting) != 1 {
		t.Fatalf("unexpected legacy detail: %+v, %v", detail, err)
	}
	effect, balance := detail.Effects[0], detail.Resulting[0]
	if effect.Target != "account_value" || effect.Classification != "remeasurement" || effect.Direction != "added" ||
		effect.Money == nil || effect.Money.Amount != "15" || balance.Amount != "15" || balance.Currency != "USD" {
		t.Fatalf("legacy debt should retain the stored owed magnitude: %+v, %+v", effect, balance)
	}
}

func TestReadOnlyTrendDoesNotPresentDirtySnapshot(t *testing.T) {
	const dirty = "2026-11-29"
	now := time.Date(2026, 12, 1, 6, 0, 0, 0, time.UTC)
	evidence, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), "complete", now)
	if err != nil {
		t.Fatal(err)
	}
	date, prices, fx := evidence.Overview.ValuationReadDate, evidence.Overview.PriceReferenceDates, evidence.Overview.FXReferenceDates
	if date != "2026-12-01" || prices.Oldest != "2026-11-30" || fx.Oldest != dirty {
		t.Fatalf("reference dates: read %s, prices %+v, FX %+v", date, prices, fx)
	}
	db, err := sqlite.Open(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.SQL.Exec("UPDATE history_snapshot_state SET dirty_from=?, dirty_to=?, input_generation=input_generation+1", dirty, dirty); err != nil {
		_ = db.Close()
		t.Fatal(err)
	}
	if err := db.CheckpointWAL(t.Context()); err != nil {
		_ = db.Close()
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}

	readOnly, err := sqlite.OpenReadOnlyForVerify(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer readOnly.Close()
	app := application.NewService(sqlite.NewRepository(readOnly))
	app.SetClock(func() time.Time { return now })
	trend, err := portfolio.NewService(app).NetWorthTrend(application.WithReadOnlyTrend(t.Context()), "30d")
	if err != nil {
		t.Fatal(err)
	}
	var gaps []string
	for _, point := range trend.Points {
		if point.Status == "missing" && point.NetWorth == nil {
			gaps = append(gaps, point.LocalDate)
		}
	}
	if len(gaps) != 1 || gaps[0] != dirty {
		t.Fatalf("unexpected gaps: %v", gaps)
	}
}

func TestMaintenanceScenariosKeepManualAndExecutableWorkDistinct(t *testing.T) {
	now := time.Date(2026, 12, 1, 6, 0, 0, 0, time.UTC)
	for _, tt := range []struct {
		scenario, kind, action string
		executable             bool
	}{
		{"maintenance-manual", "missing_manual_price", "manual_entry", false},
		{"maintenance-manual", "missing_manual_fx", "manual_entry", false},
		{"maintenance-blocked", "missing_agent_price", "none", false},
		{"maintenance-snapshot", "snapshot_outdated", "repair", true},
	} {
		t.Run(tt.scenario+"/"+tt.kind, func(t *testing.T) {
			evidence, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), tt.scenario, now)
			if err != nil {
				t.Fatal(err)
			}
			health := evidence.Health
			if health == nil || health.Healthy || (health.ExecutableCount > 0) != tt.executable {
				t.Fatalf("unexpected initial maintenance status: %+v", health)
			}
			for _, issue := range health.Issues {
				if issue.Kind == tt.kind && issue.Action == tt.action && issue.Executable == tt.executable {
					if tt.executable && (health.SnapshotDays != 1 || issue.RangeStart != "2026-11-30" || issue.RangeEnd != issue.RangeStart) {
						t.Fatalf("expected exactly one local date: %+v", health)
					}
					return
				}
			}
			t.Fatalf("expected local %s issue: %+v", tt.kind, health)
		})
	}
}

func TestWealthBoundaryUsesLedgerMidnightAndReadOnlyFacts(t *testing.T) {
	// December 2 in Kiritimati while the clock is still December 1 UTC.
	now := time.Date(2026, 12, 1, 11, 0, 0, 0, time.UTC)
	evidence, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), "wealth-boundary", now)
	if err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.OpenReadOnlyForVerify(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := application.NewService(sqlite.NewRepository(db))
	app.SetClock(func() time.Time { return now })
	series, err := app.HistoricalOverviewSeries(t.Context(), "2026-11-28", "2026-12-01")
	if err != nil {
		t.Fatal(err)
	}
	expected := []string{"0", "12.3456", "12.3457", "12.3457"}
	if len(series.Points) != len(expected) || series.Overview.Timezone != "Pacific/Kiritimati" {
		t.Fatalf("unexpected ledger dates: %+v", series.Points)
	}
	for index, point := range series.Points {
		cutoff, parseErr := time.Parse(time.RFC3339Nano, point.CutoffAt)
		if parseErr != nil || cutoff.UTC().Format(time.TimeOnly) != "09:59:59" ||
			point.NetWorth == nil || *point.NetWorth != expected[index] || !point.Available {
			t.Fatalf("unexpected point %s: %+v %v", point.Date, point, parseErr)
		}
	}
	comparison, err := app.HistoricalOverview(t.Context(), "2026-12-01", "current")
	if err != nil {
		t.Fatal(err)
	}
	if comparison.Right == nil || !comparison.Right.Current || comparison.Right.NetWorth == nil ||
		*comparison.Right.NetWorth != "17.3458" || comparison.Change == nil ||
		comparison.Change.NetWorth == nil || *comparison.Change.NetWorth != "5.0001" {
		t.Fatalf("current activity leaked into the closed day or was omitted from live wealth: %+v", comparison)
	}
}

func TestWealthReplayKeepsDirtyStoredSnapshotSeparate(t *testing.T) {
	now := time.Date(2026, 12, 1, 11, 0, 0, 0, time.UTC)
	evidence, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), "maintenance-snapshot", now)
	if err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.OpenReadOnlyForVerify(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := application.NewService(sqlite.NewRepository(db))
	app.SetClock(func() time.Time { return now })
	const day = "2026-11-30"
	overview, err := app.HistoricalOverview(t.Context(), day, "")
	if err != nil {
		t.Fatal(err)
	}
	if overview.Left.NetWorth == nil || *overview.Left.NetWorth != "115.25" {
		t.Fatalf("replay did not use corrected quote: %+v", overview.Left)
	}
	var stored, dirty string
	var revisions int
	err = db.SQL.QueryRow("SELECT MAX(net_worth_amount), count(*) FROM daily_valuation_snapshots WHERE local_date = ?", day).Scan(&stored, &revisions)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.SQL.QueryRow("SELECT dirty_from FROM history_snapshot_state").Scan(&dirty); err != nil {
		t.Fatal(err)
	}
	if stored != "115" || revisions != 1 || dirty != day {
		t.Fatalf("inspection changed stored history: value=%s revisions=%d dirty=%s", stored, revisions, dirty)
	}
}

func TestAssetChangesSyntheticAttribution(t *testing.T) {
	now := time.Date(2026, 12, 1, 6, 0, 0, 0, time.UTC)
	for _, scenario := range []string{"asset-changes", "asset-changes-balanced"} {
		t.Run(scenario, func(t *testing.T) {
			seed, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), scenario, now)
			if err != nil {
				t.Fatal(err)
			}
			e := seed.AssetChanges
			if e == nil || e.From != "2026-11-27" || e.To != "2026-11-30" || e.ZeroDate != "2026-11-26" ||
				e.CashAccountID == "" || e.USDAccountID == "" || e.BrokerageID == "" || e.InstrumentID == "" || e.TransferID == "" {
				t.Fatalf("missing asset changes evidence: %+v", e)
			}
			change := e.Change
			if !change.Available || change.Status != "ok" || change.ResidualIssueCount != 0 ||
				change.Summary.ChangeRate == nil || *change.Summary.ChangeRate != "0.35" ||
				change.Summary.BeginningValue == nil || change.Summary.BeginningValue.Amount != "200" ||
				change.Summary.EndingValue == nil || change.Summary.EndingValue.Amount != "270" ||
				change.Summary.Change == nil || change.Summary.Change.Amount != "70" || change.Summary.Change.Currency != "CNY" {
				t.Fatalf("unexpected Go boundaries or coverage: %+v", change)
			}
			db, err := sqlite.Open(seed.Database)
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			app := application.NewService(sqlite.NewRepository(db))
			app.SetClock(func() time.Time { return now })
			structure, err := analysis.NewService(app).NativeAssetStructure(t.Context(), analysis.NativeAssetStructureRequest{
				Query: analysis.AnalysisQueryRequest{From: e.From, To: e.To, IncludeCash: true, Valuation: "native"}, Granularity: "day",
			})
			if err != nil || structure.Currency != "CNY" || len(structure.Points) != 4 {
				t.Fatalf("structure API: %+v, %v", structure, err)
			}
			last := structure.Points[3]
			if last.Positive != change.Summary.EndingValue.Amount || last.Date != e.To || last.Quality != "verified" || len(last.Assets) != 2 ||
				last.Assets[0].Key != "cash" || last.Assets[0].Amount != "126" || last.Assets[1].Key != "stock" || last.Assets[1].Amount != "144" {
				t.Fatalf("structure counted a transfer twice or diverged from Assets: %+v", last)
			}

			want := map[string]string{"external_flow": "20", "price_change": "20", "fx_impact": "34", "fee": "-1"}
			if scenario == "asset-changes-balanced" {
				if e.ConversionID == "" {
					t.Fatal("balanced case is missing its explicit FX activity")
				}
				want["fx_conversion_spread"] = "-3"
			}
			if len(change.Waterfall) != len(want) {
				t.Fatalf("unexpected Go drivers: %+v", change.Waterfall)
			}
			for _, row := range change.Waterfall {
				amount := want[row.Key]
				if amount == "" || row.Amount == nil || row.Amount.Amount != amount || row.Amount.Currency != "CNY" {
					t.Fatalf("driver %s: %+v, want %s CNY", row.Key, row.Amount, amount)
				}
				delete(want, row.Key)
			}
			if !e.Zero.Available || e.Zero.Summary.Change == nil || e.Zero.Summary.Change.Amount != "0" ||
				e.Zero.Summary.ChangeRate == nil || *e.Zero.Summary.ChangeRate != "0" || len(e.Zero.Waterfall) != 0 {
				t.Fatalf("flat period did not yield an observed zero: %+v", e.Zero)
			}
		})
	}
}

func TestAssetChartLayoutFixtureHasBothRemaindersAndVariedHistoricalTiles(t *testing.T) {
	now := time.Date(2026, 12, 1, 6, 0, 0, 0, time.UTC)
	seed, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), "asset-chart-layout", now)
	if err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.OpenReadOnlyForVerify(seed.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := application.NewService(sqlite.NewRepository(db))
	app.SetClock(func() time.Time { return now })
	broker := ""
	for _, path := range seed.Overview.AssetComposition.Paths {
		if path.InstitutionName == "Broker A" {
			broker = path.AccountID
			break
		}
	}
	if broker == "" {
		t.Fatal("missing chart fixture brokerage")
	}
	detail, err := account.NewService(app).Detail(t.Context(), broker)
	if err != nil {
		t.Fatal(err)
	}
	if detail.Valuation == nil || detail.Valuation.Composition == nil || detail.CompositionChart == nil {
		t.Fatalf("missing account chart data: %+v", detail)
	}
	composition, chart := detail.Valuation.Composition, detail.CompositionChart
	if composition.TotalExact != "1795.25" || len(composition.Details) != 12 || len(composition.Types) != 9 ||
		chart.ByType == nil || chart.ByType.AmountExact != "66" || len(chart.ByType.Keys) != 2 ||
		chart.ByDetail == nil || chart.ByDetail.AmountExact != "126.25" || len(chart.ByDetail.Keys) != 5 {
		t.Fatalf("unexpected layout fixture composition: total %s, chart %+v", composition.TotalExact, chart)
	}
	history, err := app.ReadWealthHistory(t.Context(), "2026-11-30", "2026-11-29")
	if err != nil || history.Left.AssetConcentration == nil || history.Right == nil {
		t.Fatalf("missing historical treemap fixture: %+v, %v", history, err)
	}
	assets := history.Left.AssetConcentration.Assets
	if history.Left.AssetConcentration.Positive != "1815.25" || len(assets) != 14 ||
		assets[0].Amount != "720" || assets[len(assets)-2].Amount != "0.25" || assets[len(assets)-1].Amount != "0" {
		t.Fatalf("unexpected asset tiles: %+v", assets)
	}
}
