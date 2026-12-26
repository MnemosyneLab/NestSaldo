package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestReturnDividendNeedsFXAtPaymentEvenWhenCashIsExcluded(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, close, known, total, rate string
	}{
		{"flat", "100", "0", "70", "0.7"},
		{"price gain", "105", "5", "75", "0.75"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			f := newAccountingGainFixture(t, "1", "100")
			f.now = f.now.AddDate(0, 0, 1)
			paid := f.now
			if _, err := f.service.SetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
				t.Fatal(err)
			}
			if _, err := f.service.RecordChange(ctx, domain.CashDividendInput{
				HouseholdID: f.boot.Household.ID, HoldingID: f.holdings[0].ID,
				Amount: mustMoney(t, "10", "USD"), EffectiveAt: paid,
			}); err != nil {
				t.Fatal(err)
			}
			f.now = paid.Add(time.Hour)
			if _, err := f.service.AppendManualInstrumentQuote(ctx, f.instrument.ID, tc.close, f.now.Format(time.RFC3339), false); err != nil {
				t.Fatal(err)
			}
			f.now = f.now.AddDate(0, 0, 1)
			query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold},
				From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment}
			checkPartial := func() {
				t.Helper()
				trend, err := f.service.ReturnTrend(ctx, query, ReturnTrendLinkedRate)
				if err != nil {
					t.Fatal(err)
				}
				if trend.Status != domain.CompletenessPartial || trend.Rate != nil || trend.Coverage != (domain.RateCoverage{TotalDays: 1}) ||
					trend.MissingValuationDays != 1 || trend.Amount == nil || trend.Amount.Amount().String() != tc.known {
					t.Fatalf("return with unpriced dividend: %+v", trend)
				}
				calendar, err := f.service.ReturnCalendar(ctx, query, "", "day")
				if err != nil {
					t.Fatal(err)
				}
				if len(calendar.Days) != 1 || calendar.Summary.AmountStatus != ReturnAmountPartial || calendar.Summary.ReturnRate != nil {
					t.Fatalf("calendar with unpriced dividend: %+v", calendar)
				}
				day := calendar.Days[0]
				if len(calendar.Issues) != 1 || len(day.Issues) != 1 || day.Issues[0] != calendar.Issues[0] ||
					day.Issues[0].Date != query.From || day.Issues[0].MissingPaymentFXPair != "USD/CNY" {
					t.Fatalf("expected the payment date and USD/CNY gap: %+v", calendar.Issues)
				}
				if day.ReturnRate != nil || day.RateMissingReason != "valuation_missing" || day.AmountStatus != ReturnAmountPartial ||
					day.BeginningInvestedValue == nil || day.EndingInvestedValue == nil || day.EndingInvestedValue.Amount().String() != tc.close {
					t.Fatalf("priced holding with unpriced dividend: %+v", day)
				}
				for _, part := range day.Composition {
					if part.Component == domain.ReturnDividendInterest {
						t.Fatalf("unpriced dividend shown as measured: %+v", part)
					}
				}
				groups, err := f.service.Contribution(ctx, query, ContributionTotalReturn, ContributionGroupInstrument, ContributionSortAmountDesc)
				if err != nil {
					t.Fatal(err)
				}
				if len(groups.Rows) != 1 || groups.Rows[0].Rate != nil || groups.Rows[0].Status != domain.CompletenessPartial {
					t.Fatalf("instrument has a rate without its dividend: %+v", groups.Rows)
				}
				categories, err := f.service.Categories(ctx, query, CategoryDividendInterest)
				if err != nil {
					t.Fatal(err)
				}
				if len(categories.Rows) != 0 || categories.Total != nil {
					t.Fatalf("unpriced dividend attributed as zero: %+v", categories)
				}
			}
			checkPartial()
			// A rate available at the close still cannot price the earlier payment.
			if _, err := f.service.AppendManualFXQuote(ctx, "USD", "CNY", "8", paid.Add(time.Minute).Format(time.RFC3339)); err != nil {
				t.Fatal(err)
			}
			checkPartial()
			if _, err := f.service.AppendManualFXQuote(ctx, "USD", "CNY", "7", paid.Add(-time.Hour).Format(time.RFC3339)); err != nil {
				t.Fatal(err)
			}
			trend, err := f.service.ReturnTrend(ctx, query, ReturnTrendLinkedRate)
			if err != nil {
				t.Fatal(err)
			}
			if trend.Status != domain.CompletenessOK || trend.Coverage.RatedDays != 1 || trend.MissingValuationDays != 0 ||
				trend.Amount == nil || trend.Amount.Amount().String() != tc.total || trend.Rate == nil || trend.Rate.String() != tc.rate {
				t.Fatalf("return after backfill: %+v", trend)
			}
		})
	}
}

func TestReturnMissingTaxFXOnlyAffectsAssociatedHoldings(t *testing.T) {
	t.Parallel()
	for _, associated := range []bool{false, true} {
		f := newAccountingGainFixture(t, "1", "100")
		ctx := t.Context()
		f.now = f.now.AddDate(0, 0, 1)
		id := f.accounts[0].Account.ID
		usd := mustMoney(t, "2", "USD")
		if _, err := f.service.RecordChange(ctx, domain.MoneyAddedInput{
			HouseholdID: f.boot.Household.ID, AccountID: id, Amount: usd, Reason: domain.ReasonIncome, EffectiveAt: f.now,
		}); err != nil {
			t.Fatal(err)
		}
		f.now = f.now.Add(time.Minute)
		tax := domain.MoneyRemovedInput{HouseholdID: f.boot.Household.ID, AccountID: id, Amount: usd, Reason: domain.ReasonTax, EffectiveAt: f.now}
		if associated {
			tax.HoldingID = &f.holdings[0].ID
		}
		if _, err := f.service.RecordChange(ctx, tax); err != nil {
			t.Fatal(err)
		}
		if _, err := f.service.AppendManualInstrumentQuote(ctx, f.instrument.ID, "100", "", false); err != nil {
			t.Fatal(err)
		}
		f.now = f.now.AddDate(0, 0, 1)
		query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold},
			From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment}
		day, err := f.service.ReturnDay(ctx, query, query.To)
		if err != nil {
			t.Fatal(err)
		}
		if associated {
			if day.ReturnRate != nil || !day.ValuationMissing || day.Status != domain.CompletenessPartial {
				t.Fatalf("unpriced tax on holding: %+v", day)
			}
		} else if day.ReturnRate == nil || !day.ReturnRate.IsZero() || day.Status != domain.CompletenessOK {
			t.Fatalf("unrelated tax changed measured zero: %+v", day)
		}
	}
}

func TestCategoryDetailSkipsFeeWithoutPaymentFX(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	f := newAccountingGainFixture(t, "1", "100")
	f.now = f.now.AddDate(0, 0, 1)
	id := f.accounts[0].Account.ID
	if _, err := f.service.SetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := f.service.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: f.boot.Household.ID, AccountID: id, Amount: mustMoney(t, "4", "USD"), Reason: domain.ReasonIncome, EffectiveAt: f.now,
	}); err != nil {
		t.Fatal(err)
	}
	fee := func() string {
		t.Helper()
		f.now = f.now.Add(time.Minute)
		saved, err := f.service.RecordChange(ctx, domain.MoneyRemovedInput{
			HouseholdID: f.boot.Household.ID, AccountID: id, HoldingID: &f.holdings[0].ID,
			Amount: mustMoney(t, "2", "USD"), Reason: domain.ReasonFee, EffectiveAt: f.now,
		})
		if err != nil {
			t.Fatal(err)
		}
		return saved.Activity.ID.String()
	}
	unpriced := fee()
	f.now = f.now.Add(time.Minute)
	if _, err := f.service.AppendManualFXQuote(ctx, "USD", "CNY", "7", f.now.Format(time.RFC3339)); err != nil {
		t.Fatal(err)
	}
	priced := fee()
	f.now = f.now.AddDate(0, 0, 1)
	query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold},
		From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase, IncludeCash: true, Basis: domain.ReturnBasisInvestment}
	detail, err := f.service.CategoryDetail(ctx, query, CategoryFees, id.String())
	if err != nil {
		t.Fatal(err)
	}
	refs := detail.ActivityRefs
	if len(refs) != 1 || refs[0].ActivityID != priced || refs[0].Amount == nil || refs[0].Amount.Amount().String() != "-14" {
		t.Fatalf("expected just the fee with payment FX: %+v", refs)
	}
	if _, err := f.service.AppendManualFXQuote(ctx, "USD", "CNY", "6", "2026-09-26T11:00:00Z"); err != nil {
		t.Fatal(err)
	}
	detail, err = f.service.CategoryDetail(ctx, query, CategoryFees, id.String())
	if err != nil {
		t.Fatal(err)
	}
	amounts := make(map[string]string)
	for _, ref := range detail.ActivityRefs {
		if ref.Amount != nil {
			amounts[ref.ActivityID] = ref.Amount.Amount().String()
		}
	}
	if len(detail.ActivityRefs) != 2 || amounts[unpriced] != "-12" || amounts[priced] != "-14" {
		t.Fatalf("fees after backfill: %v", amounts)
	}
}

func TestReturnMixedDividendsNeedFXForPaymentAndReversal(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	f := newAccountingGainFixture(t, "1", "100")
	f.now = f.now.AddDate(0, 0, 1)
	if _, err := f.service.SetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	pay := func(amount, currency string) domain.ActivityID {
		t.Helper()
		f.now = f.now.Add(time.Minute)
		saved, err := f.service.RecordChange(ctx, domain.CashDividendInput{
			HouseholdID: f.boot.Household.ID, HoldingID: f.holdings[0].ID,
			Amount: mustMoney(t, amount, currency), EffectiveAt: f.now,
		})
		if err != nil {
			t.Fatal(err)
		}
		return saved.Activity.ID
	}
	pay("3", "CNY")
	foreign := pay("10", "USD")
	paid := f.now
	f.now = paid.Add(time.Hour)
	if _, err := f.service.UndoChange(ctx, foreign); err != nil {
		t.Fatal(err)
	}
	if _, err := f.service.AppendManualInstrumentQuote(ctx, f.instrument.ID, "100", "", false); err != nil {
		t.Fatal(err)
	}
	f.now = f.now.AddDate(0, 0, 1)
	query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeInstrument, ID: f.instrument.ID.String()},
		From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment}
	check := func(amount string, partial bool) {
		t.Helper()
		day, err := f.service.ReturnDay(ctx, query, query.To)
		if err != nil {
			t.Fatal(err)
		}
		if day.ReturnAmount == nil || day.ReturnAmount.Amount().String() != amount || day.ValuationMissing != partial {
			t.Fatalf("expected %s CNY, partial=%t: %+v", amount, partial, day)
		}
		if partial {
			if len(day.Issues) != 1 || day.Issues[0].MissingPaymentFXPair != "USD/CNY" {
				t.Fatalf("expected a single gap for the payment and reversal: %+v", day.Issues)
			}
			if day.Status != domain.CompletenessPartial || day.AmountStatus != ReturnAmountPartial || day.ReturnRate != nil {
				t.Fatalf("incomplete dividend FX: %+v", day)
			}
		} else if len(day.Issues) != 0 || day.Status != domain.CompletenessOK || day.AmountStatus != ReturnAmountComplete || day.ReturnRate == nil || day.ReturnRate.String() != "0.03" {
			t.Fatalf("priced USD payment and reversal should offset: %+v", day)
		}
	}
	check("3", true)
	if _, err := f.service.AppendManualFXQuote(ctx, "USD", "CNY", "7", paid.Add(time.Minute).Format(time.RFC3339)); err != nil {
		t.Fatal(err)
	}
	check("-67", true) // Only the reversal can use this rate.
	if _, err := f.service.AppendManualFXQuote(ctx, "USD", "CNY", "7", paid.Add(-time.Minute).Format(time.RFC3339)); err != nil {
		t.Fatal(err)
	}
	check("3", false)
}
