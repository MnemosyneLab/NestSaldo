package application

import (
	"cmp"
	"context"
	"math/big"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type WealthReportEvents struct {
	Household  []WealthReportEvent         `json:"household"`
	Unpriced   []WealthReportEvent         `json:"unpriced"`
	Currencies []WealthReportEventCurrency `json:"currencies"`
	Milestones []WealthReportMilestone     `json:"milestones"`
}

type WealthReportEventCurrency struct {
	Currency string              `json:"currency"`
	Top      []WealthReportEvent `json:"top"`
}

// Money is a positive transaction magnitude, never a net worth contribution.
// For a transfer Base values only the outgoing leg. OtherMoney retains the
// actual receipt, including when the two currencies differ.
type WealthReportEvent struct {
	ActivityID     string            `json:"activityId"`
	Date           string            `json:"date"`
	Kind           string            `json:"kind"`
	AccountID      string            `json:"accountId"`
	Name           string            `json:"name"`
	Money          domain.MoneyView  `json:"money"`
	OtherAccountID string            `json:"otherAccountId,omitempty"`
	OtherName      string            `json:"otherName,omitempty"`
	OtherMoney     *domain.MoneyView `json:"otherMoney,omitempty"`
	Base           *domain.MoneyView `json:"base,omitempty"`
	FXID           string            `json:"fxId,omitempty"`
}

type WealthReportMilestone struct {
	Kind      string            `json:"kind"`
	Before    WealthReportPoint `json:"before"`
	After     WealthReportPoint `json:"after"`
	Threshold *domain.MoneyView `json:"threshold,omitempty"`
}

// Select one principal from the recorded activity. An incomplete transfer
// cannot be paired by matching the amount or time of another activity.
func reportEventLegs(a *domain.Activity) (*domain.ActivityEffect, *domain.ActivityEffect) {
	var primary, receipt, quantity *domain.ActivityEffect
	switch a.Kind {
	case domain.ActivityCashTransfer, domain.ActivityFXConversion, domain.ActivityBuy, domain.ActivitySell, domain.ActivityCashDividend:
	default:
		return nil, nil
	}
	for i := range a.Effects {
		e := &a.Effects[i]
		if e.ActivityID != a.ID || e.Validate() != nil {
			return nil, nil
		}
		if e.Quantity != nil {
			if quantity != nil || e.Role != domain.EffectRoleQuantity || e.Classification != domain.ClassificationTradePrincipal {
				return nil, nil
			}
			quantity = e
			continue
		}
		if e.Money == nil {
			return nil, nil
		}
		if e.Role == domain.EffectRoleFee && e.Classification == domain.ClassificationFee {
			continue
		}
		if e.Role == domain.EffectRoleTransferTo {
			if receipt != nil || e.Direction != domain.EffectAdded || e.Classification != domain.ClassificationInternalTransfer {
				return nil, nil
			}
			receipt = e
		} else if primary == nil {
			primary = e
		} else {
			return nil, nil
		}
	}
	if primary == nil || (quantity != nil) != (a.Kind == domain.ActivityBuy || a.Kind == domain.ActivitySell) {
		return nil, nil
	}
	if a.Kind == domain.ActivityCashTransfer || a.Kind == domain.ActivityFXConversion {
		if receipt == nil || primary.Role != domain.EffectRoleTransferFrom || primary.Direction != domain.EffectRemoved ||
			primary.Classification != domain.ClassificationInternalTransfer || receipt.ID == primary.ID {
			return nil, nil
		}
		sameAccount := *primary.AccountID == *receipt.AccountID
		sameCurrency := primary.Money.Currency() == receipt.Money.Currency()
		if sameAccount != (a.Kind == domain.ActivityFXConversion) ||
			sameCurrency && (sameAccount || !primary.Money.Amount().Equal(receipt.Money.Amount())) {
			return nil, nil
		}
		return primary, receipt
	}
	if receipt != nil || primary.Target != domain.EffectTargetAccountCash {
		return nil, nil
	}
	if a.Kind == domain.ActivityCashDividend {
		if primary.Role != domain.EffectRoleAmount || primary.Direction != domain.EffectAdded ||
			primary.Classification != domain.ClassificationIncome || a.DividendDetail == nil ||
			a.DividendDetail.Amount.Currency() != primary.Money.Currency() || !a.DividendDetail.Amount.Amount().Equal(primary.Money.Amount()) {
			return nil, nil
		}
	} else {
		trade := a.TradeDetail
		if trade == nil || string(trade.Side) != a.Kind.String() || primary.Role != domain.EffectRolePrincipal ||
			primary.Classification != domain.ClassificationTradePrincipal || (primary.Direction == domain.EffectRemoved) != (a.Kind == domain.ActivityBuy) ||
			trade.Gross.Currency() != primary.Money.Currency() || !trade.Gross.Amount().Equal(primary.Money.Amount()) ||
			quantity.Direction == primary.Direction || trade.HoldingID != *quantity.HoldingID || trade.InstrumentID != *quantity.InstrumentID ||
			!trade.Quantity.Decimal().Equal(quantity.Quantity.Decimal()) {
			return nil, nil
		}
	}
	return primary, nil
}

type reportEventCandidate struct {
	event WealthReportEvent
	at    time.Time
	value *big.Rat
}

// Bound the retained evidence per scope. Unpriced candidates have equal
// scores and are ordered by instant, without comparing unlike currencies.
type reportEventTop []reportEventCandidate

func (top reportEventTop) add(event WealthReportEvent, at time.Time, value *big.Rat) reportEventTop {
	top = append(top, reportEventCandidate{event, at, value})
	slices.SortFunc(top, func(a, b reportEventCandidate) int {
		return cmp.Or(b.value.Cmp(a.value), b.at.Compare(a.at), cmp.Compare(a.event.ActivityID, b.event.ActivityID))
	})
	return top[:min(3, len(top))]
}

func (top reportEventTop) rows() []WealthReportEvent {
	rows := make([]WealthReportEvent, len(top))
	for i, row := range top {
		rows[i] = row.event
	}
	return rows
}

func buildWealthReportEvents(ctx context.Context, input AnalysisInputs, period WealthReportPeriod, balances WealthReportBalances, history reportAccountHistory) (*WealthReportEvents, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	loc, err := displayLedgerLocation(&input.Origin)
	if err != nil {
		return nil, err
	}
	h := input.Portfolio.Household
	if h == nil {
		return nil, &domain.Error{Code: domain.ErrNotFound, Message: "household was not found"}
	}
	accounts := make(map[domain.AccountID]domain.Account)
	for _, r := range input.Portfolio.Accounts {
		if r.Account.HouseholdID == h.ID {
			accounts[r.Account.ID] = r.Account
		}
	}
	eligible := func(id domain.AccountID, at time.Time) bool {
		a, ok := accounts[id]
		return ok && history.includes(a, at, domain.AccountEligibleForNetWorth(a))
	}
	// Economic corrections are already resolved by the analysis loader.
	// An ordinary undo only cancels the highlight once its own date closes.
	excluded := make(map[domain.ActivityID]bool)
	for i := range input.Activities {
		a := &input.Activities[i]
		if a.HouseholdID == h.ID && a.ReversesActivityID != nil && a.EffectiveAt.In(loc).Format(time.DateOnly) <= period.To {
			excluded[*a.ReversesActivityID] = true
		}
	}
	var priced, unpriced reportEventTop
	native := make(map[domain.CurrencyCode]reportEventTop)
	for i := range input.Activities {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		a := &input.Activities[i]
		date := a.EffectiveAt.In(loc).Format(time.DateOnly)
		if a.ID == "" || a.HouseholdID != h.ID || date < period.From || date > period.To || excluded[a.ID] || a.ReversesActivityID != nil {
			continue
		}
		first, second := reportEventLegs(a)
		if first == nil || !eligible(*first.AccountID, a.EffectiveAt) || second != nil && !eligible(*second.AccountID, a.EffectiveAt) {
			continue
		}
		excluded[a.ID] = true
		m := first.Money
		row := WealthReportEvent{ActivityID: a.ID.String(), Date: date, Kind: a.Kind.String(),
			AccountID: first.AccountID.String(), Name: accounts[*first.AccountID].Name,
			Money: domain.MoneyView{Amount: m.CanonicalAmount(), Currency: m.Currency()}}
		if second != nil {
			row.OtherAccountID, row.OtherName = second.AccountID.String(), accounts[*second.AccountID].Name
			row.OtherMoney = &domain.MoneyView{Amount: second.Money.CanonicalAmount(), Currency: second.Money.Currency()}
		}
		// Match the attribution kernel's quote preference and event cutoff.
		// Neither a later close nor the receipt is a substitute for a quote.
		original := rationalFromDecimal(m.Amount())
		value := original
		if m.Currency() == h.BaseCurrency {
			row.Base = new(row.Money)
		} else if q := fxQuoteAt(input.FXQuotes, input.Portfolio.FXPreferences, h.ID, m.Currency(), h.BaseCurrency, a.EffectiveAt); q != nil && q.ID != "" {
			value, err = domain.ConvertFXAmountExact(m.Amount(), m.Currency(), h.BaseCurrency, *q)
			if err != nil {
				return nil, err
			}
			baseView, err := rationalMoneyView(value, h.BaseCurrency)
			if err != nil {
				return nil, err
			}
			row.FXID = q.ID.String()
			row.Base = &baseView
		}
		if row.Base == nil {
			unpriced = unpriced.add(row, a.EffectiveAt, new(big.Rat))
		} else {
			priced = priced.add(row, a.EffectiveAt, value)
		}
		native[m.Currency()] = native[m.Currency()].add(row, a.EffectiveAt, original)
		if second != nil && second.Money.Currency() != m.Currency() {
			currency := second.Money.Currency()
			native[currency] = native[currency].add(row, a.EffectiveAt, rationalFromDecimal(second.Money.Amount()))
		}
	}
	milestones, err := reportMilestones(ctx, loc, period, balances)
	if err != nil || len(native) == 0 && len(milestones) == 0 {
		return nil, err
	}
	out := &WealthReportEvents{Household: priced.rows(), Unpriced: unpriced.rows(),
		Currencies: []WealthReportEventCurrency{}, Milestones: milestones}
	for currency, top := range native {
		out.Currencies = append(out.Currencies, WealthReportEventCurrency{Currency: currency.String(), Top: top.rows()})
	}
	slices.SortFunc(out.Currencies, func(a, b WealthReportEventCurrency) int { return cmp.Compare(a.Currency, b.Currency) })
	return out, nil
}

// Milestones compare confirmed daily closes within this observation window.
// A starting point is not a previous close. A gap disqualifies the affected
// series because the first crossing may be hidden inside that gap.
func reportMilestones(ctx context.Context, loc *time.Location, period WealthReportPeriod, balances WealthReportBalances) ([]WealthReportMilestone, error) {
	rows := []WealthReportMilestone{}
	if period.Kind != "year" {
		return rows, nil
	}
	start, _, count, err := analysisDateRange(period.From, period.To)
	if err != nil {
		return nil, err
	}
	series := balances.Household
	if len(series.Trend) != count {
		return rows, nil
	}
	currency := domain.CurrencyCode(series.Currency)
	var positive, threshold, cleared *WealthReportMilestone
	var prevNet, prevDebt wealthHighlightDay
	netOK, debtOK := true, true
	hadDebt := false
	next := decimal.NewFromInt(10_000)
	for i := -1; i < count; i++ {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		row, day := series.Opening, start.AddDate(0, 0, i)
		if i == -1 {
			if period.OpeningBasis != "closed_day" {
				continue
			}
			day, err = analysisPreviousExistingCivilDateLabel(start, loc)
			if err != nil {
				return nil, err
			}
		} else {
			row = series.Trend[i]
			if _, err := historicalOverviewDayCutoff(day, loc); nonexistentHistoricalCivilDate(err) {
				continue
			} else if err != nil {
				return nil, err
			}
		}
		if row.Date != day.Format(time.DateOnly) {
			return rows, nil
		}
		net, err := highlightDay(day, row.NetWorth, currency)
		if err != nil {
			return nil, err
		}
		debt, err := highlightDay(day, row.Liabilities, currency)
		if err != nil {
			return nil, err
		}
		netOK = netOK && net.verified
		debtOK = debtOK && debt.verified && !debt.value.IsNegative()
		if netOK {
			if prevNet.verified && positive == nil && !prevNet.value.IsPositive() && net.value.IsPositive() {
				positive = &WealthReportMilestone{Kind: "net_positive", Before: prevNet.point(currency), After: net.point(currency)}
			}
			// Keep the first date of the highest new power of ten. Consume
			// thresholds already met at the baseline without awarding them.
			for next.LessThanOrEqual(net.value) {
				if prevNet.verified {
					threshold = &WealthReportMilestone{Kind: "net_threshold", Before: prevNet.point(currency), After: net.point(currency),
						Threshold: &domain.MoneyView{Amount: next.String(), Currency: currency}}
				}
				next = next.Shift(1)
			}
		}
		// Track nonzero liabilities across both household and verified native
		// currency series so a small foreign balance that rounds to zero in the
		// base currency keeps debt outstanding until it actually reaches zero.
		hasDebt := debt.verified && debt.value.IsPositive()
		if debtOK {
			for _, native := range balances.Currencies {
				var nativeRow WealthReportBalance
				if i == -1 {
					nativeRow = native.Opening
				} else if i >= len(native.Trend) {
					debtOK = false
					break
				} else {
					nativeRow = native.Trend[i]
				}
				if nativeRow.Date != row.Date {
					debtOK = false
					break
				}
				v := nativeRow.Liabilities
				if v.Status != string(domain.CompletenessOK) || v.Estimated {
					debtOK = false
					break
				}
				nativeDebt, err := highlightDay(day, v, domain.CurrencyCode(native.Currency))
				if err != nil {
					return nil, err
				}
				if !nativeDebt.verified || nativeDebt.value.IsNegative() {
					debtOK = false
					break
				}
				if nativeDebt.value.IsPositive() {
					hasDebt = true
				}
			}
		}
		if debtOK {
			if i >= 0 && cleared == nil && prevDebt.verified && hadDebt && !hasDebt {
				cleared = &WealthReportMilestone{Kind: "debt_zero", Before: prevDebt.point(currency), After: debt.point(currency)}
			}
			hadDebt = hasDebt
		}
		prevNet, prevDebt = net, debt
	}
	if netOK && positive != nil {
		rows = append(rows, *positive)
	}
	if netOK && threshold != nil {
		rows = append(rows, *threshold)
	}
	if debtOK && cleared != nil {
		rows = append(rows, *cleared)
	}
	slices.SortStableFunc(rows, func(a, b WealthReportMilestone) int { return cmp.Compare(a.After.Date, b.After.Date) })
	return rows, nil
}
