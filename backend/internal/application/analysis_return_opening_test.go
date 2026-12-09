package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func TestANTOpeningReturnUsesFullPurchaseCost(t *testing.T) {
	t.Parallel()
	input, instrumentID := antReturnFixture(t, "")
	query := domain.AnalysisQuery{
		Scope: domain.AnalysisScope{Kind: domain.ScopeInstrument, ID: instrumentID.String()},
		From:  "2026-11-09", To: "2026-12-06", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment,
	}
	for _, tt := range []struct {
		valuation domain.Valuation
		amount    string
		percent   string
		capital   string
		firstDay  string
	}{
		{domain.ValuationBase, "1055.6794", "33.60", "3142.3615", "-7.03"},
		{domain.ValuationNative, "158.96", "33.75", "471.04", "-6.97"},
	} {
		t.Run(string(tt.valuation), func(t *testing.T) {
			query := query
			query.Valuation = tt.valuation
			result, err := ComputeAnalysis(input, query)
			if err != nil {
				t.Fatal(err)
			}
			firstDay := result.DailyReturns[14]
			if firstDay.Date != "2026-11-23" || firstDay.InvestedCapital == nil || firstDay.InvestedCapital.CanonicalAmount() != tt.capital ||
				firstDay.Rate == nil || firstDay.Rate.Shift(2).StringFixed(2) != tt.firstDay {
				t.Fatalf("first purchase day = %+v, want capital %s and return %s%%", firstDay, tt.capital, tt.firstDay)
			}
			if result.ReturnAmount == nil || result.ReturnAmount.CanonicalAmount() != tt.amount || result.ReturnRate == nil ||
				result.ReturnRate.Shift(2).StringFixed(2) != tt.percent || result.Coverage != (domain.RateCoverage{RatedDays: 14, TotalDays: 28}) {
				t.Fatalf("period amount = %v, rate = %v, coverage = %+v, want %s and %s%% on 14 of 28 days", result.ReturnAmount, result.ReturnRate, result.Coverage, tt.amount, tt.percent)
			}
			t.Logf("linked return %s%%, return amount %s %s", result.ReturnRate.Shift(2).StringFixed(2), result.ReturnAmount.CanonicalAmount(), result.ReturnAmount.Currency())

			// The contributions view folds a household-level analysis by instrument.
			query.Scope = domain.AnalysisScope{Kind: domain.ScopeHousehold}
			query.IncludeCash = true
			household, err := ComputeAnalysis(input, query)
			if err != nil {
				t.Fatal(err)
			}
			contribution, err := projectContribution(household, "", query, ContributionTotalReturn, ContributionGroupInstrument, ContributionSortAmountDesc)
			if err != nil {
				t.Fatal(err)
			}
			for _, row := range contribution.Rows {
				if row.Key != instrumentID.String() {
					continue
				}
				if row.Amount == nil || row.Amount.CanonicalAmount() != tt.amount || row.Rate == nil || !row.Rate.Equal(*result.ReturnRate) {
					t.Fatalf("contribution = %+v, want %s with linked rate %s", row, tt.amount, result.ReturnRate)
				}
				return
			}
			t.Fatal("missing ANT contribution")
		})
	}
}

func TestReturnWeightsAddOnPurchaseAgainstAdoptedSessionClose(t *testing.T) {
	t.Parallel()
	for _, tt := range []struct {
		name, date      string
		opening         string
		remaining, span int64
	}{
		// Both marked closes occur at 05:00 Singapore time on the following day.
		{"overnight close", "2026-11-24", "438.2", 407, 1440},
		// The US Thanksgiving holiday carries Wednesday's mark at both ends.
		// Wednesday's 05:00 close is the opening mark, but there is no new
		// Thursday close to extend that day's end past midnight.
		{"carried close", "2026-11-26", "413.95", 107, 1140},
	} {
		t.Run(tt.name, func(t *testing.T) {
			input, instrumentID := antReturnFixture(t, tt.date)
			query := domain.AnalysisQuery{
				Scope: domain.AnalysisScope{Kind: domain.ScopeInstrument, ID: instrumentID.String()},
				From:  domain.LocalDate(tt.date), To: domain.LocalDate(tt.date), Valuation: domain.ValuationNative, Basis: domain.ReturnBasisInvestment,
			}
			result, err := ComputeAnalysis(input, query)
			if err != nil {
				t.Fatal(err)
			}
			weight := decimal.NewFromInt(tt.remaining).Div(decimal.NewFromInt(tt.span))
			capital := decimal.RequireFromString(tt.opening).Add(decimal.NewFromInt(90).Mul(weight))
			daily := result.DailyReturns[0]
			if daily.InvestedCapital == nil || !daily.InvestedCapital.Amount().Equal(capital.Round(4)) || daily.Amount == nil ||
				daily.Rate == nil || !daily.Rate.Equal(daily.Amount.Amount().Div(capital)) {
				t.Fatalf("daily return = %+v, want capital %s", daily, capital)
			}
			groups, err := FoldReturnGroups(result, GroupByInstrument)
			if err != nil {
				t.Fatal(err)
			}
			if len(groups) != 1 || groups[0].ReturnRate == nil || !groups[0].ReturnRate.Equal(*daily.Rate) {
				t.Fatalf("grouped return = %+v, want the daily rate %s", groups, daily.Rate)
			}

			query.Scope = domain.AnalysisScope{Kind: domain.ScopeHousehold}
			query.IncludeCash = true
			household, err := ComputeAnalysis(input, query)
			if err != nil {
				t.Fatal(err)
			}
			accounts, err := FoldReturnGroups(household, GroupByAccount)
			if err != nil {
				t.Fatal(err)
			}
			if household.ReturnRate == nil || len(accounts) != 1 || accounts[0].ReturnRate == nil || !accounts[0].ReturnRate.Equal(*household.ReturnRate) {
				t.Fatalf("grouped account return = %+v, want household rate %v with the internal trade legs canceled", accounts, household.ReturnRate)
			}
		})
	}
}

// Reproduce the ANT transaction and the endpoint quotes in an isolated ledger
// fixture with synthetic account, holding and activity identities.
func antReturnFixture(t *testing.T, addOnDate string) (AnalysisInputs, domain.InstrumentID) {
	t.Helper()
	householdID := domain.NewHouseholdID()
	origin := analysisOrigin(t, householdID, "Asia/Singapore")
	household := &domain.Household{ID: householdID, BaseCurrency: "CNY"}
	account := analysisAccount(householdID, "USD", domain.TrackingHoldings, domain.RoleAsset)
	instrumentID, holdingID := domain.NewInstrumentID(), domain.NewHoldingID()
	market := "NASDAQ"
	instrument := domain.Instrument{ID: instrumentID, HouseholdID: householdID, Name: "ANT", Type: domain.InstrumentStock, QuoteCurrency: "USD", MarketCode: &market}
	holding := domain.Holding{ID: holdingID, AccountID: account.ID, InstrumentID: instrumentID}
	input := AnalysisInputs{Origin: origin, Portfolio: domain.PortfolioSnapshot{
		Origin: &origin, Household: household, Accounts: []domain.AccountRecord{{Account: account}},
		Instruments: []domain.Instrument{instrument}, Holdings: []domain.Holding{holding},
	}}
	state := reviewChangeState(t, householdID, reviewAccountState(t, account, "0"))
	state.Now = time.Date(2026, 12, 7, 0, 0, 0, 0, time.UTC)
	state.Timezone = origin.Timezone
	state.Cash[account.ID] = map[domain.CurrencyCode]domain.Money{"USD": mustMoney(t, "1000", "USD")}
	state.Holdings[holdingID] = domain.ChangeHoldingState{ID: holdingID, AccountID: account.ID, InstrumentID: instrumentID, InstrumentName: instrument.Name, Currency: "USD", Current: mustQuantity(t, "0")}
	state.Instruments[instrumentID] = instrument
	const firstDate = "2026-11-23"
	buy := func(date, quantity, gross, fee string) {
		t.Helper()
		at, err := time.Parse(time.RFC3339, date+"T22:13:00+08:00")
		if err != nil {
			t.Fatal(err)
		}
		commission := mustMoney(t, fee, "USD")
		input.Activities = append(input.Activities, reviewApplyChange(t, &state, domain.TradeInput{
			HouseholdID: householdID, Side: domain.TradeBuy, SettlementAccountID: account.ID, HoldingID: holdingID,
			InstrumentID: instrumentID, Quantity: mustQuantity(t, quantity), Gross: mustMoney(t, gross, "USD"), Fee: &commission, EffectiveAt: at,
		}))
	}
	buy(firstDate, "5", "468.85", "2.19")
	if addOnDate != "" {
		buy(addOnDate, "1", "90", "1")
	}
	addFX := func(at time.Time, value string) domain.FXQuote {
		t.Helper()
		rate, err := domain.ParseFxRate(value)
		if err != nil {
			t.Fatal(err)
		}
		quote := domain.FXQuote{ID: domain.NewFXQuoteID(), HouseholdID: householdID, BaseCurrency: "CNY", QuoteCurrency: "USD", Rate: rate, QuotedAt: at}
		input.FXQuotes = append(input.FXQuotes, quote)
		return quote
	}
	for day := 8; day < 23; day++ {
		date := time.Date(2026, 11, day, 0, 0, 0, 0, time.UTC)
		fx := addFX(date.Add(24*time.Hour-time.Millisecond), "0.14990")
		cash := reviewExactItem(t, account.ID, "USD", "1000", decimal.NewFromInt(1000).Div(fx.Rate.Decimal()).String(), nil, nil, "", fx.ID.String())
		holding := analysisItem(t, account.ID, "USD", "0", "0", &holdingID, &instrumentID, "", "")
		input.Snapshots = append(input.Snapshots, analysisSnapshot(date.Format(time.DateOnly), cash, holding))
	}
	var close domain.InstrumentQuote
	for _, mark := range []struct{ date, price, cnyToUSD string }{
		{"2026-11-23", "87.63999939", "0.14999"},
		{"2026-11-24", "81.91000366", "0.15009"},
		{"2026-11-25", "82.79000092", "0.15000"},
		{"2026-11-26", "", "0.15009"},
		{"2026-11-27", "91.87999725", "0.15026"},
		{"2026-11-28", "", "0.15029"},
		{"2026-11-29", "", "0.15032"},
		{"2026-11-30", "106.44999695", "0.15038"},
		{"2026-12-01", "110.76000214", "0.15034"},
		{"2026-12-02", "111.77999878", "0.15024"},
		{"2026-12-03", "121.04000092", "0.15026"},
		{"2026-12-04", "126", "0.15019"},
		{"2026-12-05", "", "0.15015"},
		{"2026-12-06", "", "0.15007"},
	} {
		date, err := time.Parse(time.DateOnly, mark.date)
		if err != nil {
			t.Fatal(err)
		}
		if mark.price != "" {
			at := date.Add(21 * time.Hour)
			close = domain.InstrumentQuote{ID: domain.NewInstrumentQuoteID(), InstrumentID: instrumentID, UnitPrice: mustUnitPrice(t, mark.price), Currency: "USD",
				ObservationKind: string(InstrumentObservationClose), EffectiveDate: mark.date, ValueEffectiveAt: at, QuotedAt: at,
				TimestampBasis: string(TimestampBasisSessionClose)}
			input.InstrumentQuotes = append(input.InstrumentQuotes, close)
		}
		fx := addFX(date.Add(24*time.Hour-time.Millisecond), mark.cnyToUSD)
		shares := int64(5)
		cashAmount := decimal.RequireFromString("528.96")
		if addOnDate != "" && mark.date >= addOnDate {
			shares++
			cashAmount = cashAmount.Sub(decimal.NewFromInt(91))
		}
		native := close.UnitPrice.Decimal().Mul(decimal.NewFromInt(shares))
		item := reviewExactItem(t, account.ID, "USD", native.String(), native.Div(fx.Rate.Decimal()).String(), &holdingID, &instrumentID, close.ID.String(), fx.ID.String())
		cash := reviewExactItem(t, account.ID, "USD", cashAmount.String(), cashAmount.Div(fx.Rate.Decimal()).String(), nil, nil, "", fx.ID.String())
		snapshot := analysisSnapshot(mark.date, item, cash)
		snapshot.CutoffAt = date.Add(16*time.Hour - time.Millisecond) // End of the same date in Singapore.
		input.Snapshots = append(input.Snapshots, snapshot)
	}
	return input, instrumentID
}
