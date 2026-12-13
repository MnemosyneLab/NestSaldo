package application

import (
	"cmp"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type WealthReportActivity struct {
	Accounts []WealthReportCashAccount `json:"accounts"`
	Top      []WealthReportCashEvent   `json:"top"`
}

type WealthReportCashAccount struct {
	AccountID string            `json:"accountId"`
	Name      string            `json:"name"`
	Income    *domain.MoneyView `json:"income,omitempty"`
	Expenses  *domain.MoneyView `json:"expenses,omitempty"`
}

// Events retain their signed contribution. Account expenses use the same
// cost convention as the period summary, including a negative refund.
type WealthReportCashEvent struct {
	ActivityID string           `json:"activityId"`
	Date       string           `json:"date"`
	AccountID  string           `json:"accountId"`
	Name       string           `json:"name"`
	Kind       string           `json:"kind"`
	Money      domain.MoneyView `json:"money"`
}

type reportCashAmounts struct {
	income, expenses decimal.Decimal
}

func (v *reportCashAmounts) add(bucket domain.AttributionBucket, amount decimal.Decimal) {
	if bucket == domain.BucketIncome {
		v.income = v.income.Add(amount)
	} else {
		v.expenses = v.expenses.Sub(amount)
	}
}

func (v reportCashAmounts) matches(day domain.ComponentDay, currency domain.CurrencyCode) bool {
	income, inCurrency, hasIncome := assetBucketAmount(day, domain.BucketIncome)
	spending, outCurrency, hasSpending := assetBucketAmount(day, domain.BucketSpending)
	return (!hasIncome || inCurrency == currency) && (!hasSpending || outCurrency == currency) &&
		v.income.Equal(income) && v.expenses.Equal(spending.Neg())
}

// AttributedEffect.Amount is already rounded to four places. Recover the
// exact value through the classifier's own conversion on the same capture,
// checking the activity link and the rounded contribution before grouping.
func reportCashAmount(input AnalysisInputs, query domain.AnalysisQuery, account domain.Account, activity *domain.Activity, effect domain.AttributedEffect) (decimal.Decimal, bool, error) {
	source := effect.SourceEffect
	if source.ID == "" || source.AccountID == nil || *source.AccountID != account.ID || effect.Component.AccountID != account.ID ||
		source.Money == nil || source.Money.Currency() != effect.Component.Currency || effect.ReturnComponent != nil {
		return decimal.Zero, false, nil
	}
	for _, leg := range activity.Effects {
		if leg.ID != source.ID || leg.ActivityID != activity.ID || leg.AccountID == nil || *leg.AccountID != account.ID ||
			leg.Money == nil || leg.Money.Currency() != source.Money.Currency() || !leg.Money.Amount().Equal(source.Money.Amount()) ||
			leg.Direction != source.Direction || leg.Target != source.Target {
			continue
		}
		value, known, err := (analysisUniverse{}).effectAmountForComponent(*activity, leg, effect.Component, input, query)
		if err != nil || !known {
			return decimal.Zero, false, err
		}
		value = signedDirection(leg.Direction, value)
		if account.IsLiability() && leg.Target == domain.EffectTargetAccountValue {
			value = value.Neg()
		}
		return value, value.RoundBank(assetProjectionPrecision).Equal(effect.Amount.Amount()), nil
	}
	return decimal.Zero, false, nil
}

func buildWealthReportActivity(assets domain.PeriodAnalysisResult, input AnalysisInputs, a WealthReportAnalysis) (*WealthReportActivity, error) {
	if a.Status != domain.CompletenessOK || a.ResidualIssueCount != 0 || a.AttributionGap == nil || a.AttributionGap.Amount != "0" ||
		a.Income == nil || a.Expenses == nil || input.Portfolio.Household == nil {
		return nil, nil
	}
	currency := a.Income.Currency
	if currency == "" || currency != a.Expenses.Currency || currency != a.AttributionGap.Currency ||
		(assets.Query.Valuation == domain.ValuationBase && currency != input.Portfolio.Household.BaseCurrency) ||
		(assets.Query.Scope.Kind == domain.ScopeCurrency && currency.String() != assets.Query.Scope.ID) {
		return nil, nil
	}
	loc, err := displayLedgerLocation(&input.Origin)
	if err != nil {
		return nil, err
	}
	accounts := make(map[domain.AccountID]domain.Account, len(input.Portfolio.Accounts))
	for _, record := range input.Portfolio.Accounts {
		accounts[record.Account.ID] = record.Account
	}
	activities := make(map[domain.ActivityID]*domain.Activity, len(input.Activities))
	for i := range input.Activities {
		activities[input.Activities[i].ID] = &input.Activities[i]
	}
	type cashEvent struct {
		WealthReportCashEvent
		exact decimal.Decimal
	}
	byActivity := make(map[domain.ActivityID]cashEvent)
	byAccount := make(map[domain.AccountID]reportCashAmounts)
	seen := make(map[domain.ActivityEffectID]bool)
	for i := range assets.Days {
		day := &assets.Days[i]
		if day.Status != domain.CompletenessOK || day.ValuationMissing || day.ValuationAwaitingConfirmation {
			return nil, nil
		}
		var daily reportCashAmounts
		for _, effect := range day.AttributedEffects {
			if effect.AssetBucket == nil || (*effect.AssetBucket != domain.BucketIncome && *effect.AssetBucket != domain.BucketSpending) {
				continue
			}
			source := effect.SourceEffect
			id := source.ActivityID
			activity := activities[id]
			account := accounts[day.Component.AccountID]
			if id == "" || activity == nil || seen[source.ID] || account.Name == "" || effect.Amount.Currency() != currency ||
				activity.EffectiveAt.In(loc).Format(time.DateOnly) != day.Date {
				return nil, nil
			}
			amount, known, err := reportCashAmount(input, assets.Query, account, activity, effect)
			if err != nil || !known {
				return nil, err
			}
			seen[source.ID] = true
			bucket := *effect.AssetBucket
			event, exists := byActivity[id]
			if !exists {
				event.WealthReportCashEvent = WealthReportCashEvent{ActivityID: id.String(), Date: day.Date,
					AccountID: account.ID.String(), Name: account.Name, Kind: string(bucket)}
			} else if event.AccountID != account.ID.String() || event.Kind != string(bucket) {
				// A single event link cannot truthfully label mixed cash legs.
				return nil, nil
			}
			event.exact = event.exact.Add(amount)
			byActivity[id] = event
			daily.add(bucket, amount)
			total := byAccount[account.ID]
			total.add(bucket, amount)
			byAccount[account.ID] = total
		}
		if !daily.matches(*day, currency) {
			return nil, nil
		}
	}
	if len(byActivity) == 0 {
		return nil, nil
	}

	// No rounding remainder is silently assigned to an account. If the
	// published subtotals cannot add up, keep only the original summary.
	amount := func(value decimal.Decimal) *domain.MoneyView {
		return &domain.MoneyView{Amount: value.String(), Currency: currency}
	}
	result := &WealthReportActivity{Top: []WealthReportCashEvent{}}
	var sum reportCashAmounts
	volume := make(map[string]decimal.Decimal, len(byAccount))
	for id, v := range byAccount {
		income, cost := v.income.RoundBank(assetProjectionPrecision), v.expenses.RoundBank(assetProjectionPrecision)
		sum.income, sum.expenses = sum.income.Add(income), sum.expenses.Add(cost)
		volume[id.String()] = v.income.Abs().Add(v.expenses.Abs())
		result.Accounts = append(result.Accounts, WealthReportCashAccount{AccountID: id.String(), Name: accounts[id].Name,
			Income: amount(income), Expenses: amount(cost)})
	}
	if sum.income.String() != a.Income.Amount || sum.expenses.String() != a.Expenses.Amount {
		return nil, nil
	}
	slices.SortFunc(result.Accounts, func(a, b WealthReportCashAccount) int {
		return cmp.Or(volume[b.AccountID].Cmp(volume[a.AccountID]), cmp.Compare(a.AccountID, b.AccountID))
	})
	events := make([]cashEvent, 0, len(byActivity))
	for _, event := range byActivity {
		value := event.exact.RoundBank(assetProjectionPrecision)
		if !value.IsZero() {
			event.Money = *amount(value)
			events = append(events, event)
		}
	}
	slices.SortFunc(events, func(a, b cashEvent) int {
		return cmp.Or(b.exact.Abs().Cmp(a.exact.Abs()), cmp.Compare(a.Date, b.Date), cmp.Compare(a.ActivityID, b.ActivityID))
	})
	for _, event := range events[:min(3, len(events))] {
		result.Top = append(result.Top, event.WealthReportCashEvent)
	}
	return result, nil
}
