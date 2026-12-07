package application

import (
	"slices"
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
