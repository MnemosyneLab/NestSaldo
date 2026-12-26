package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func TestSameDayReturnPaymentRounding(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name               string
		payments           []string
		rates              []string
		inverse, fee, undo bool
		want               string
	}{
		{name: "split", payments: []string{"0.01", "0.01"}, rates: []string{"0.334"}, want: "0.0067"},
		{name: "single", payments: []string{"0.02"}, rates: []string{"0.334"}, want: "0.0067"},
		// Both payments use their own FX observation. Neither the last quote
		// nor the separately rounded event amounts produce the right total.
		{name: "intraday", payments: []string{"0.01", "0.01"}, rates: []string{"0.334", "0.344"}, want: "0.0068"},
		{name: "undo", payments: []string{"0.01", "0.01", "0.01"}, rates: []string{"0.334"}, undo: true, want: "0.0067"},
		{name: "fees", payments: []string{"0.01", "0.01"}, rates: []string{"0.334"}, fee: true, want: "-0.0067"},
		// Three recurring quotients of 0.0001/6 sum to exactly 0.00005.
		{name: "inverse fee tie", payments: []string{"0.0001", "0.0001", "0.0001"}, rates: []string{"6"}, inverse: true, fee: true, want: "0"},
		{name: "inverse tie", payments: []string{"0.0001", "0.0001", "0.0001"}, rates: []string{"6"}, inverse: true, want: "0"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			f := newAccountingGainFixture(t, "1", "100")
			f.now = f.now.AddDate(0, 0, 1)
			if _, err := f.service.SetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
				t.Fatal(err)
			}
			id := f.accounts[0].Account.ID
			holding := f.holdings[0].ID
			component := domain.ReturnDividendInterest
			if tc.fee {
				component = domain.ReturnInvestmentFee
				if _, err := f.service.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: f.boot.Household.ID, AccountID: id, Amount: mustMoney(t, "1", "USD"), Reason: domain.ReasonIncome, EffectiveAt: f.now}); err != nil {
					t.Fatal(err)
				}
			}
			for i, payment := range tc.payments {
				f.now = f.now.Add(time.Minute)
				if i < len(tc.rates) {
					base, counter := "USD", "CNY"
					if tc.inverse {
						base, counter = counter, base
					}
					if _, err := f.service.AppendManualFXQuote(ctx, base, counter, tc.rates[i], f.now.Format(time.RFC3339)); err != nil {
						t.Fatal(err)
					}
				}
				f.now = f.now.Add(time.Minute)
				money := mustMoney(t, payment, "USD")
				if tc.fee {
					if _, err := f.service.RecordChange(ctx, domain.MoneyRemovedInput{HouseholdID: f.boot.Household.ID, AccountID: id, HoldingID: &holding, Amount: money, Reason: domain.ReasonFee, EffectiveAt: f.now}); err != nil {
						t.Fatal(err)
					}
					continue
				}
				saved, err := f.service.RecordChange(ctx, domain.CashDividendInput{HouseholdID: f.boot.Household.ID, HoldingID: holding, Amount: money, EffectiveAt: f.now})
				if err != nil {
					t.Fatal(err)
				}
				if tc.undo && i == len(tc.payments)-1 {
					f.now = f.now.Add(time.Minute)
					if _, err := f.service.UndoChange(ctx, saved.Activity.ID); err != nil {
						t.Fatal(err)
					}
				}
			}
			if _, err := f.service.AppendManualInstrumentQuote(ctx, f.instrument.ID, "100", "", false); err != nil {
				t.Fatal(err)
			}
			f.now = f.now.AddDate(0, 0, 1)
			query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment}
			check := func(label string, got *domain.SignedMoney) {
				t.Helper()
				if got == nil {
					t.Fatalf("%s missing, want %s CNY", label, tc.want)
				}
				if got.Currency() != "CNY" || got.CanonicalAmount() != tc.want {
					t.Fatalf("%s = %s %s, want %s CNY", label, got.CanonicalAmount(), got.Currency(), tc.want)
				}
			}
			calendar, err := f.service.ReturnCalendar(ctx, query, "", "day")
			if err != nil {
				t.Fatal(err)
			}
			if calendar.Status != domain.CompletenessOK || len(calendar.Days) != 1 || len(calendar.Months) != 1 {
				t.Fatalf("calendar: %+v", calendar)
			}
			day := calendar.Days[0]
			check("day", day.ReturnAmount)
			check("month", calendar.Months[0].ReturnAmount)
			check("period", calendar.Summary.ReturnAmount)
			if len(day.Composition) != 1 || day.Composition[0].Component != component {
				t.Fatalf("composition: %+v", day.Composition)
			}
			check("composition", day.Composition[0].Amount)
			rate := decimal.RequireFromString(tc.want).Div(decimal.NewFromInt(100))
			if day.ReturnRate == nil || !day.ReturnRate.Equal(rate) {
				t.Fatalf("day rate=%v, want %v", day.ReturnRate, rate)
			}
			trend, err := f.service.ReturnTrend(ctx, query, ReturnTrendCumulativeAmount)
			if err != nil {
				t.Fatal(err)
			}
			if len(trend.Points) != 1 {
				t.Fatalf("trend: %+v", trend)
			}
			check("cumulative", trend.Points[0].Value)
			check("trend", trend.Amount)
			if !rate.IsZero() {
				if len(trend.Sources) != 1 || trend.Sources[0].Key != string(component) {
					t.Fatalf("sources: %+v", trend.Sources)
				}
				check("source", trend.Sources[0].Amount)
				item, err := f.service.ContributionItem(ctx, query, ContributionTotalReturn, ContributionGroupInstrument, f.instrument.ID.String())
				if err != nil {
					t.Fatal(err)
				}
				if len(item.Components) != 1 || item.Components[0].Key != string(component) || len(item.ByAccount) != 1 {
					t.Fatalf("contribution item: %+v", item)
				}
				check("contribution", item.Amount)
				check("contribution component", item.Components[0].Amount)
				check("contribution account", item.ByAccount[0].Amount)
			}
			kind, key := CategoryDividendInterest, f.instrument.ID.String()
			if tc.fee {
				query.IncludeCash = true
				kind, key = CategoryFees, id.String()
			}
			categories, err := f.service.Categories(ctx, query, kind)
			if err != nil {
				t.Fatal(err)
			}
			check("category", categories.Total)
			if len(categories.Rows) != 1 || categories.Rows[0].Key != key {
				t.Fatalf("categories: %+v", categories.Rows)
			}
			check("category row", categories.Rows[0].Amount)
			detail, err := f.service.CategoryDetail(ctx, query, kind, key)
			if err != nil {
				t.Fatal(err)
			}
			wantRefs := len(tc.payments)
			if tc.undo {
				wantRefs++
			}
			if len(detail.Children) != 1 || len(detail.ActivityRefs) != wantRefs {
				t.Fatalf("detail: %+v", detail)
			}
			check("category child", detail.Children[0].Amount)
			if tc.name == "split" {
				for _, ref := range detail.ActivityRefs {
					if ref.Amount == nil || ref.Amount.CanonicalAmount() != "0.0033" {
						t.Fatalf("event: %+v", ref)
					}
				}
				f.now = time.Date(2026, 10, 1, 12, 0, 0, 0, time.UTC)
				report, err := f.service.GenerateWealthReport(ctx, freshnessSeptember, false)
				if err != nil {
					t.Fatal(err)
				}
				saved, err := f.service.ReadWealthReport(ctx, report.Period.ID, report.Version)
				if err != nil {
					t.Fatal(err)
				}
				for _, r := range []WealthReportDetail{report, saved} {
					if r.Analysis.InvestmentReturn == nil || r.Analysis.InvestmentReturn.Amount != tc.want || r.Analysis.InvestmentReturn.Currency != "CNY" {
						t.Fatalf("wealth return: %+v", r.Analysis)
					}
				}
			}
		})
	}
}
