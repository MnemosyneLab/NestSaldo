package application

import (
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestAssetStructureClosesAndBucketCoverage(t *testing.T) {
	t.Parallel()
	cashID, brokerID, debtID := domain.NewAccountID(), domain.NewAccountID(), domain.NewAccountID()
	stockID, termID := domain.NewInstrumentID(), domain.NewInstrumentID()
	stockHolding, termHolding := domain.NewHoldingID(), domain.NewHoldingID()
	quote := domain.NewInstrumentQuoteID()
	provisionalReason := snapshotHistoryCoverageMissingReason
	balance := func(account domain.AccountID, amount string) domain.DailyValuationSnapshotItem {
		return domain.DailyValuationSnapshotItem{AccountID: account, NativeCurrency: "CNY", NativeAmount: amount,
			BaseAmountExact: amount, Complete: amount != ""}
	}
	stock := func(amount string) domain.DailyValuationSnapshotItem {
		return domain.DailyValuationSnapshotItem{AccountID: brokerID, HoldingID: &stockHolding, InstrumentID: &stockID,
			NativeCurrency: "USD", NativeAmount: "20", BaseAmountExact: amount, Complete: amount != ""}
	}
	term := domain.DailyValuationSnapshotItem{AccountID: brokerID, HoldingID: &termHolding, InstrumentID: &termID,
		NativeCurrency: "CNY", NativeAmount: "25", BaseAmountExact: "25", Complete: true}
	close := func(date string, items ...domain.DailyValuationSnapshotItem) domain.DailyValuationSnapshot {
		return domain.DailyValuationSnapshot{ID: domain.NewDailyValuationSnapshotID(), LocalDate: date, Currency: "CNY", Revision: 2,
			ComponentCount: len(items), Items: items}
	}
	carriedStock := stock("100")
	carriedStock.Complete, carriedStock.MissingReason, carriedStock.QuoteID = false, &provisionalReason, strPtr(quote.String())
	input := AnalysisInputs{
		Origin: domain.HistoryOrigin{Timezone: "Pacific/Kiritimati", StartedAt: time.Date(2026, 11, 1, 0, 0, 0, 0, time.UTC)},
		Portfolio: domain.PortfolioSnapshot{Household: &domain.Household{BaseCurrency: "CNY"}, Accounts: []domain.AccountRecord{
			{Account: domain.Account{ID: cashID, AccountType: domain.TypeBankAccount, TrackingMode: domain.TrackingBalance, BalanceSheetRole: domain.RoleAsset}},
			{Account: domain.Account{ID: brokerID, AccountType: domain.TypeBrokerage, TrackingMode: domain.TrackingHoldings, BalanceSheetRole: domain.RoleAsset}},
			{Account: domain.Account{ID: debtID, AccountType: domain.TypeLoan, TrackingMode: domain.TrackingBalance, BalanceSheetRole: domain.RoleLiability}},
		}, Instruments: []domain.Instrument{{ID: stockID, Type: domain.InstrumentStock}, {ID: termID, Type: domain.InstrumentBankInvestmentProduct}}},
		InstrumentQuotes: []domain.InstrumentQuote{{ID: quote, InstrumentID: stockID, SourceKind: domain.QuoteSourceManual}},
		Snapshots: []domain.DailyValuationSnapshot{
			close("2026-11-28", balance(cashID, "75"), stock("50"), term, balance(debtID, "80")),
			close("2026-11-29", balance(cashID, "75"), stock(""), term),
			close("2026-11-30", balance(cashID, "75"), carriedStock, term, balance(debtID, "")),
			close("2026-12-01", balance(cashID, "0")),
			close("2026-12-03", balance(cashID, "100"), stock("30"), term),
		},
	}
	query := domain.AnalysisQuery{From: "2026-11-28", To: "2026-12-03", Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold},
		Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true}
	project := func(granularity AssetTrendGranularity) AssetStructureResult {
		t.Helper()
		value, err := projectAssetStructure(t.Context(), input, structureOwnership{}, query, granularity)
		if err != nil {
			t.Fatal(err)
		}
		return value
	}
	daily := project(TrendDay)
	if daily.Currency != "CNY" || daily.Timezone != "Pacific/Kiritimati" || daily.OpeningBasis != "missing" || len(daily.Points) != 6 {
		t.Fatalf("calendar or missing baseline: %+v", daily)
	}
	first, incomplete, provisional, zero, absent, last := daily.Points[0], daily.Points[1], daily.Points[2], daily.Points[3], daily.Points[4], daily.Points[5]
	if first.Positive != "150" || first.Quality != "verified" || len(first.Assets) != 3 || first.Assets[1].Amount != "75" || first.Assets[1].Percent != "50" {
		t.Fatalf("valuation denominator, classes or debt boundary: %+v", first)
	}
	if incomplete.GapReason != "incomplete" || len(incomplete.Assets) != 0 || provisional.Positive != "200" || provisional.Quality != "provisional" ||
		zero.GapReason != "zero" || zero.Positive != "0" || absent.GapReason != "snapshot" || last.Positive != "155" || last.ContinuityRun == provisional.ContinuityRun {
		t.Fatalf("gap, zero, provisional, missing liability or continuation handling: %+v", daily.Points)
	}
	weekly := project(TrendWeek)
	if len(weekly.Points) != 2 || weekly.Points[0].Date != "2026-11-28" || weekly.Points[0].BucketEnd != "2026-11-29" || weekly.Points[0].MissingDays != 1 ||
		weekly.Points[1].Date != "2026-12-03" || weekly.Points[1].MissingDays != 2 || weekly.Points[1].Positive != "155" ||
		!slices.Equal(weekly.Points[1].BucketGaps, []string{"zero", "snapshot"}) {
		t.Fatalf("weekly bucket fallbacks or level aggregation: %+v", weekly.Points)
	}
	monthly := project(TrendMonth)
	if len(monthly.Points) != 2 || monthly.Points[0].Date != "2026-11-30" || monthly.Points[0].Positive != "200" ||
		monthly.Points[1].Date != "2026-12-03" || monthly.Points[1].Positive != "155" {
		t.Fatalf("month close selection: %+v", monthly.Points)
	}
	query.IncludeCash = false
	withoutCash := project(TrendDay)
	if point := withoutCash.Points[0]; point.Positive != "75" || len(point.Assets) != 2 {
		t.Fatalf("cash scope filter changed other asset classes: %+v", point)
	}
}

func TestAssetStructureNarrowLoaderMatchesFullOracleAndInvalidatesMemo(t *testing.T) {
	// Deliberately serial because enableReviewSQLMetrics uses a global SQL stats collector.
	s, db, owner, now := overviewFixture(t)
	ctx := t.Context()

	partner, err := s.CreateMember(ctx, "Partner")
	if err != nil {
		t.Fatal(err)
	}
	cash := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "CNY", "100")
	broker := overviewAccount(t, s, owner, "Broker", "brokerage", "asset", "holdings", "CNY", "")
	card := overviewAccount(t, s, owner, "Card", "credit_card", "liability", "balance", "CNY", "-20")
	if _, err := s.fixtureAppendAccountCashValue(ctx, broker.Account.ID, "50", "CNY", ""); err != nil {
		t.Fatal(err)
	}
	usdStock, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "USD ETF", Type: "etf", QuoteCurrency: "USD", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	missingFXStock, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "EUR ETF", Type: "etf", QuoteCurrency: "EUR", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	holdingUSD, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: usdStock.ID.String(), Quantity: "2"})
	if err != nil {
		t.Fatal(err)
	}
	holdingEUR, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: missingFXStock.ID.String(), Quantity: "1"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualInstrumentQuote(ctx, usdStock.ID, "10", "2026-08-01", false); err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualInstrumentQuote(ctx, missingFXStock.ID, "15", "2026-08-01", false); err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualFXQuote(ctx, "USD", "CNY", "7", "2026-08-01"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureSetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	// Extra unreferenced quote history that the narrow loader must not scan.
	for day := 1; day <= 20; day++ {
		date := time.Date(2025, 1, day, 0, 0, 0, 0, time.UTC).Format(time.DateOnly)
		if _, err := s.AppendManualInstrumentQuote(ctx, usdStock.ID, "9", date, false); err != nil {
			t.Fatal(err)
		}
	}

	if _, err := s.CaptureSyntheticOriginWithCosts(ctx, "UTC", map[domain.HoldingID]string{holdingUSD.ID: "10", holdingEUR.ID: "15"}); err != nil {
		t.Fatal(err)
	}

	// Day 2: add EUR FX quote and record an income change; Day 3: change ownership of cash account to partner.
	*now = time.Date(2026, 8, 2, 12, 0, 0, 0, time.UTC)
	if _, err := s.AppendManualFXQuote(ctx, "EUR", "CNY", "8", "2026-08-02"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureSetFXPreference(ctx, "EUR", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	income, err := s.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: cash.Account.HouseholdID,
		AccountID:   cash.Account.ID,
		Amount:      mustMoney(t, "40", "CNY"),
		Reason:      domain.ReasonIncome,
		EffectiveAt: *now,
	})
	if err != nil {
		t.Fatal(err)
	}
	// Historical correction of the day-2 income.
	if _, err := s.FixChange(ctx, income.Activity.ID, domain.MoneyAddedInput{
		HouseholdID: cash.Account.HouseholdID,
		AccountID:   cash.Account.ID,
		Amount:      mustMoney(t, "60", "CNY"),
		Reason:      domain.ReasonIncome,
		EffectiveAt: *now,
	}); err != nil {
		t.Fatal(err)
	}

	*now = time.Date(2026, 8, 3, 12, 0, 0, 0, time.UTC)
	if _, err := s.UpdateAccount(ctx, cash.Account.ID, AccountInput{
		Name: cash.Account.Name, AccountType: cash.Account.AccountType.String(),
		BalanceSheetRole: string(cash.Account.BalanceSheetRole), TrackingMode: string(cash.Account.TrackingMode),
		DefaultCurrency: cash.Account.DefaultCurrency.String(), IncludeInNetWorth: true,
		OwnerIDs: []domain.MemberID{partner.ID},
	}); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 4, 12, 0, 0, 0, time.UTC)
	if _, err := s.AppendManualInstrumentQuote(ctx, usdStock.ID, "12", "2026-08-04", false); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 6, 12, 0, 0, 0, time.UTC)
	if err := s.ensureClosedDaySnapshots(ctx, "2026-08-01", "2026-08-05"); err != nil {
		t.Fatal(err)
	}

	fullOracle := func(query domain.AnalysisQuery, granularity AssetTrendGranularity) AssetStructureResult {
		t.Helper()
		query.Valuation = domain.ValuationBase
		input, err := s.analysisService().loadInputs(ctx, query)
		if err != nil {
			t.Fatalf("full oracle loadInputs(%+v): %v", query, err)
		}
		var ownership structureOwnership
		if query.Filters.MemberID != nil {
			origin, err := s.repository.HistoryOriginData(ctx, input.Origin.ID)
			if err != nil {
				t.Fatal(err)
			}
			states, err := s.repository.ListAccountStateObservations(ctx, input.Origin.HouseholdID)
			if err != nil {
				t.Fatal(err)
			}
			ownership = captureStructureOwnership(origin, states)
		}
		res, err := projectAssetStructure(ctx, input, ownership, query, granularity)
		if err != nil {
			t.Fatalf("full oracle project(%+v): %v", query, err)
		}
		return res
	}

	cases := []struct {
		name        string
		query       domain.AnalysisQuery
		granularity AssetTrendGranularity
	}{
		{
			name:        "origin household daily with missing FX on day 1 and card overpayment",
			query:       domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-01", To: "2026-08-05", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
			granularity: TrendDay,
		},
		{
			name:        "narrow range without cash weekly",
			query:       domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-02", To: "2026-08-05", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: false},
			granularity: TrendWeek,
		},
		{
			name:        "member filter across ownership change",
			query:       domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-01", To: "2026-08-05", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true, Filters: domain.AnalysisFilters{MemberID: &partner.ID}},
			granularity: TrendDay,
		},
		{
			name:        "account scope on credit card overpayment",
			query:       domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeAccount, ID: card.Account.ID.String()}, From: "2026-08-02", To: "2026-08-05", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
			granularity: TrendDay,
		},
		{
			name:        "account scope on brokerage monthly",
			query:       domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeAccount, ID: broker.Account.ID.String()}, From: "2026-08-02", To: "2026-08-05", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true},
			granularity: TrendMonth,
		},
	}

	metrics := enableReviewSQLMetrics(t, reviewFullPipelineFixture{db: db, dbPath: db.Path})
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			want := fullOracle(tc.query, tc.granularity)
			s.invalidateAnalysis()
			metrics.reset()
			got, err := s.AssetStructure(ctx, tc.query, tc.granularity)
			if err != nil {
				t.Fatalf("narrow AssetStructure: %v", err)
			}
			coldSQL := metrics.snapshot(20)
			if !reflect.DeepEqual(got, want) {
				t.Fatalf("AssetStructure mismatch:\ngot:  %+v\nwant: %+v", got, want)
			}
			for _, stmt := range coldSQL.statements {
				if strings.Contains(stmt.query, "FROM activities") {
					t.Fatalf("narrow AssetStructure queried activities: %s", stmt.query)
				}
				if strings.Contains(stmt.query, "WITH candidates AS") {
					t.Fatalf("narrow AssetStructure ran latest-quote window scan: %s", stmt.query)
				}
				if strings.Contains(stmt.query, "FROM instrument_quotes WHERE instrument_id IN") {
					t.Fatalf("narrow AssetStructure ran full quote batch scan: %s", stmt.query)
				}
			}

			// Repeat read must hit the memo without querying snapshots or quotes.
			metrics.reset()
			repeat, err := s.AssetStructure(ctx, tc.query, tc.granularity)
			if err != nil {
				t.Fatalf("repeat AssetStructure: %v", err)
			}
			repeatSQL := metrics.snapshot(10)
			if !reflect.DeepEqual(repeat, want) {
				t.Fatalf("repeat AssetStructure mismatch")
			}
			for _, stmt := range repeatSQL.statements {
				if strings.Contains(stmt.query, "daily_valuation_snapshots") || strings.Contains(stmt.query, "instrument_quotes") {
					t.Fatalf("repeat AssetStructure missed memo and queried %s", stmt.query)
				}
			}
		})
	}

	// Verify memo invalidation on quote update and clock rollover.
	q := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-08-02", To: "2026-08-05", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true}
	before, err := s.AssetStructure(ctx, q, TrendDay)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualInstrumentQuote(ctx, usdStock.ID, "20", "2026-08-04", false); err != nil {
		t.Fatal(err)
	}
	after, err := s.AssetStructure(ctx, q, TrendDay)
	if err != nil {
		t.Fatal(err)
	}
	if reflect.DeepEqual(before, after) {
		t.Fatal("AssetStructure memo did not invalidate after historical quote update")
	}
	if want := fullOracle(q, TrendDay); !reflect.DeepEqual(after, want) {
		t.Fatalf("post-write AssetStructure mismatch:\ngot:  %+v\nwant: %+v", after, want)
	}
	// Moving the clock back to 2026-08-05 must invalidate the memo and reject an unclosed day.
	*now = time.Date(2026, 8, 5, 12, 0, 0, 0, time.UTC)
	if _, err := s.AssetStructure(ctx, q, TrendDay); err == nil {
		t.Fatal("AssetStructure memo returned stale result when clock moved so To is no longer closed")
	}
}
