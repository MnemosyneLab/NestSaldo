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

// Principal is an independent view of recorded debt transactions. It does
// not enter the net worth waterfall a second time.
type WealthReportDebt struct {
	Currency  string                    `json:"currency"`
	Household bool                      `json:"household"`
	Accounts  []WealthReportDebtAccount `json:"accounts"`
	WealthReportDebtFlows
}

type WealthReportDebtFlows struct {
	Borrowed        WealthReportAmount `json:"borrowed"`
	PrincipalPaid   WealthReportAmount `json:"principalPaid"`
	InterestAndFees WealthReportAmount `json:"interestAndFees"`
}

type WealthReportDebtAccount struct {
	AccountID          string                  `json:"accountId"`
	AccountName        string                  `json:"accountName"`
	AccountType        string                  `json:"accountType"`
	Opening            WealthReportAmount      `json:"opening"`
	Closing            WealthReportAmount      `json:"closing"`
	Change             WealthReportAmount      `json:"change"`
	OpeningOverpayment WealthReportAmount      `json:"openingOverpayment"`
	ClosingOverpayment WealthReportAmount      `json:"closingOverpayment"`
	Events             []WealthReportDebtEvent `json:"events"`
	WealthReportDebtFlows
}

type WealthReportDebtEvent struct {
	ActivityID   string             `json:"activityId"`
	Date         string             `json:"date"`
	Kind         string             `json:"kind"`
	Reversal     bool               `json:"reversal"`
	Amount       WealthReportAmount `json:"amount"`
	NativeAmount *domain.MoneyView  `json:"nativeAmount,omitempty"`
}

type debtLeg struct {
	included bool
	date     string
	activity *domain.Activity
	original *domain.Activity
	effect   *domain.ActivityEffect
}

type debtLedger struct {
	account          domain.Account
	opening, closing *WealthReportBalanceSource
	// Native closings retain the signed storage basis of a credit card.
	closes map[string]string
	legs   []debtLeg
}

// Keep the event-time FX ratio exact through both levels of aggregation.
// A nil input is missing evidence, distinct from a recorded zero.
type debtFlowSum struct {
	value          big.Rat
	known, missing bool
}

func (s *debtFlowSum) add(value *big.Rat) {
	if value == nil {
		s.missing = true
		return
	}
	s.known = true
	s.value.Add(&s.value, value)
}

func (s *debtFlowSum) project(code domain.CurrencyCode) (WealthReportAmount, error) {
	if err := domain.CheckExactMoneyRange(&s.value); err != nil {
		return WealthReportAmount{}, err
	}
	sum := wealthSum{value: decimalAtMoneyBoundary(&s.value), known: s.known, missing: s.missing}
	return sum.project(code)
}

func debtEventValue(input AnalysisInputs, at time.Time, value decimal.Decimal, from, to domain.CurrencyCode) (*big.Rat, error) {
	if from == to {
		return rationalFromDecimal(value), nil
	}
	q := fxQuoteAt(input.FXQuotes, input.Portfolio.FXPreferences, input.Portfolio.Household.ID, from, to, at)
	if q == nil {
		return nil, nil
	}
	return domain.ConvertFXAmountExact(value, from, to, *q)
}

type debtTotals struct {
	borrowed, paid, charges debtFlowSum
}

func (s *debtTotals) add(kind string, amount *big.Rat) {
	switch kind {
	case "borrow":
		s.borrowed.add(amount)
	case "payment":
		s.paid.add(amount)
	case "interest", "fee", "interestOrFee":
		s.charges.add(amount)
	}
}

func (s *debtTotals) project(code domain.CurrencyCode) (out WealthReportDebtFlows, err error) {
	if out.Borrowed, err = s.borrowed.project(code); err != nil {
		return out, err
	}
	if out.PrincipalPaid, err = s.paid.project(code); err != nil {
		return out, err
	}
	out.InterestAndFees, err = s.charges.project(code)
	return out, err
}

func debtAmount(value wealthValue, code domain.CurrencyCode) (WealthReportAmount, error) {
	var sum wealthSum
	sum.add(value)
	return sum.project(code)
}

// Boundary sources already apply Account.ProjectBalance. The other side is
// zero even when FX is missing, provided the side itself is known.
func debtBoundary(source *WealthReportBalanceSource, missing, household bool, code domain.CurrencyCode) (owed, credit WealthReportAmount, err error) {
	zero := WealthReportAmount{Currency: code.String(), Amount: "0", Status: string(domain.CompletenessOK)}
	unknown := WealthReportAmount{Currency: code.String(), Status: string(domain.CompletenessUnavailable)}
	if missing || source != nil && source.NativeAmount == "" && source.BaseAmount == "" {
		return unknown, unknown, nil
	}
	if source == nil {
		return zero, zero, nil
	}
	raw := source.NativeAmount
	if household {
		raw = source.BaseAmount
	}
	result := unknown
	if raw != "" {
		v, err := decimal.NewFromString(raw)
		if err != nil {
			return owed, credit, err
		}
		result, err = debtAmount(wealthValue{amount: v, known: true, estimated: household && source.Estimated}, code)
		if err != nil {
			return owed, credit, err
		}
	}
	if source.Role == domain.RoleAsset.String() {
		return zero, result, nil
	}
	return result, zero, nil
}

// Keep the repository's economic order, including its correction tie keys.
// A payment can partly create credit and a draw can first consume credit.
// Only split explicit principal legs on days whose full replay reconciles
// between two observed card balances. Purchases and updates move the running
// balance, but cannot on their own produce a loan or a repayment.
func (d *debtLedger) cardPrincipal(loc *time.Location) (map[domain.ActivityID]decimal.Decimal, error) {
	parts := make(map[domain.ActivityID]decimal.Decimal)
	for legs := d.legs; len(legs) > 0; {
		date := legs[0].date
		n := 1
		for n < len(legs) && legs[n].date == date {
			n++
		}
		day := legs[:n]
		legs = legs[n:]
		label, err := time.Parse(time.DateOnly, date)
		if err != nil {
			return nil, err
		}
		prev, err := analysisPreviousExistingCivilDateLabel(label, loc)
		if err != nil {
			return nil, err
		}
		from, fromErr := decimal.NewFromString(d.closes[prev.Format(time.DateOnly)])
		to, toErr := decimal.NewFromString(d.closes[date])
		if fromErr != nil || toErr != nil {
			continue
		}
		end := from
		ordered := true
		for i, leg := range day {
			if i > 0 {
				last, current := day[i-1].activity, leg.activity
				if current.EffectiveAt.Before(last.EffectiveAt) ||
					current.EffectiveAt.Equal(last.EffectiveAt) && current.CreatedAt.Before(last.CreatedAt) {
					ordered = false
				}
			}
			end = end.Add(signedDirection(leg.effect.Direction, leg.effect.Money.Amount()))
		}
		if !ordered || !end.Equal(to) {
			continue
		}
		for _, leg := range day {
			amount := leg.effect.Money.Amount()
			switch leg.activity.Kind {
			case domain.ActivityDebtPayment:
				parts[leg.activity.ID] = decimal.Min(amount, decimal.Max(from, decimal.Zero))
			case domain.ActivityDebtDraw:
				parts[leg.activity.ID] = decimal.Max(decimal.Zero, amount.Sub(decimal.Max(from.Neg(), decimal.Zero)))
			}
			from = from.Add(signedDirection(leg.effect.Direction, amount))
		}
	}
	return parts, nil
}

// Inverses use the parent's classification and its principal/credit split,
// but retain their own economic date and FX. A prior-period card transaction
// may lack evidence of the split, in which case the principal is unknown.
func (l debtLeg) classify(card bool, parts map[domain.ActivityID]decimal.Decimal, add func(string, wealthValue) error) error {
	e, original := l.effect, l.original
	value := signedDirection(e.Direction, e.Money.Amount())
	switch original.Kind {
	case domain.ActivityCashIn, domain.ActivityCashOut, domain.ActivityValueUpdate:
		if original.Reason == domain.ReasonInterest || original.Reason == domain.ReasonFee {
			return add(string(original.Reason), wealthValue{amount: value, known: true})
		}
	case domain.ActivityDebtDraw, domain.ActivityDebtPayment:
		if e.Role != domain.EffectRoleDebt {
			return nil
		}
		kind, over := "borrow", "overpaymentReturn"
		if original.Kind == domain.ActivityDebtPayment {
			kind, over = "payment", "overpaymentDeposit"
			value = value.Neg()
		}
		switch e.Classification {
		case domain.ClassificationInternalTransfer:
			if original.Kind != domain.ActivityDebtDraw || !card {
				return nil
			}
			if err := add(over, wealthValue{amount: value, known: true}); err != nil {
				return err
			}
		case domain.ClassificationDebtPrincipal:
			principal := wealthValue{known: true, amount: value}
			if card {
				principal.amount, principal.known = parts[original.ID]
				if value.IsNegative() {
					principal.amount = principal.amount.Neg()
				}
			}
			if !principal.known || !principal.amount.IsZero() {
				if err := add(kind, principal); err != nil {
					return err
				}
			}
			if credit := value.Sub(principal.amount); principal.known && !credit.IsZero() {
				if err := add(over, wealthValue{known: true, amount: credit}); err != nil {
					return err
				}
			}
		default:
			return nil
		}
		// Only the cash fee belongs here. The principal cash leg mirrors the
		// debt leg and must never be added again.
		for _, fee := range l.activity.Effects {
			if fee.Role != domain.EffectRoleFee || fee.Classification != domain.ClassificationFee || fee.Money == nil {
				continue
			}
			charge := "interestOrFee"
			if original.Kind == domain.ActivityDebtDraw {
				charge = "fee"
			}
			if err := add(charge, wealthValue{known: fee.Money.Currency() == e.Money.Currency(), amount: signedDirection(fee.Direction, fee.Money.Amount()).Neg()}); err != nil {
				return err
			}
		}
	}
	return nil
}

func (d *debtLedger) project(input AnalysisInputs, household bool, missing [2]bool, parts map[domain.ActivityID]decimal.Decimal, totals *debtTotals) (out WealthReportDebtAccount, err error) {
	native := d.account.DefaultCurrency
	code := native
	if household {
		code = input.Portfolio.Household.BaseCurrency
	}
	out = WealthReportDebtAccount{AccountID: d.account.ID.String(), AccountName: d.account.Name, AccountType: d.account.AccountType.String(), Events: []WealthReportDebtEvent{}}
	out.Opening, out.OpeningOverpayment, err = debtBoundary(d.opening, missing[0], household, code)
	if err != nil {
		return out, err
	}
	out.Closing, out.ClosingOverpayment, err = debtBoundary(d.closing, missing[1], household, code)
	if err != nil {
		return out, err
	}
	delta := wealthValue{}
	if out.Closing.Amount != "" && out.Opening.Amount != "" {
		from, err := domain.ParseSignedMoney(out.Opening.Amount, code)
		if err != nil {
			return out, err
		}
		to, err := domain.ParseSignedMoney(out.Closing.Amount, code)
		if err != nil {
			return out, err
		}
		delta = wealthValue{known: true, amount: to.Amount().Sub(from.Amount()), estimated: out.Opening.Estimated || out.Closing.Estimated}
	}
	out.Change, err = debtAmount(delta, code)
	if err != nil {
		return out, err
	}
	var accountTotals debtTotals
	for _, leg := range d.legs {
		a := leg.activity
		err = leg.classify(d.account.AccountType == domain.TypeCreditCard, parts, func(kind string, v wealthValue) error {
			event := WealthReportDebtEvent{ActivityID: a.ID.String(), Date: leg.date, Kind: kind, Reversal: a.Kind == domain.ActivityReversal}
			var exact *big.Rat
			if v.known {
				event.NativeAmount = &domain.MoneyView{Currency: native, Amount: v.amount.String()}
				// Preserve the audit link even when scope is uncertain.
				if leg.included {
					var err error
					exact, err = debtEventValue(input, a.EffectiveAt, v.amount, native, code)
					if err != nil {
						return err
					}
					if exact != nil {
						if err := domain.CheckExactMoneyRange(exact); err != nil {
							return err
						}
					}
				}
			}
			amount, err := debtAmount(wealthValue{known: exact != nil, amount: decimalAtMoneyBoundary(exact)}, code)
			if err != nil {
				return err
			}
			event.Amount = amount
			out.Events = append(out.Events, event)
			totals.add(kind, exact)
			accountTotals.add(kind, exact)
			return nil
		})
		if err != nil {
			return out, err
		}
	}
	out.WealthReportDebtFlows, err = accountTotals.project(code)
	return out, err
}

func buildWealthReportDebt(ctx context.Context, input AnalysisInputs, period WealthReportPeriod, balances WealthReportBalances, history reportAccountHistory) ([]WealthReportDebt, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if input.Portfolio.Household == nil {
		return nil, &domain.Error{Code: domain.ErrNotFound, Message: "household was not found"}
	}
	loc, err := displayLedgerLocation(&input.Origin)
	if err != nil {
		return nil, err
	}
	accounts := map[domain.AccountID]*debtLedger{}
	for _, r := range input.Portfolio.Accounts {
		if r.Account.IsLiability() {
			accounts[r.Account.ID] = &debtLedger{account: r.Account, closes: map[string]string{}}
		}
	}
	if len(accounts) == 0 {
		return nil, nil
	}
	// Admission follows each captured inventory, including historical
	// accounts that are archived today. Liabilities are single-currency.
	for _, s := range input.Snapshots {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		for _, item := range s.Items {
			if d := accounts[item.AccountID]; d != nil {
				d.closes[s.LocalDate] = item.NativeAmount
			}
		}
	}
	var missing [2]bool
	gaps := map[string]bool{}
	for i := range balances.Sources {
		b := &balances.Sources[i]
		if b.Reason == "snapshot" {
			if b.Opening {
				missing[0] = true
			} else {
				gaps[b.Date] = true
			}
			continue
		}
		if d := accounts[domain.AccountID(b.AccountID)]; d != nil {
			if b.Opening {
				d.opening = b
			} else if b.Date == period.To {
				d.closing = b
			}
		}
	}
	missing[1] = gaps[period.To]
	originals := make(map[domain.ActivityID]*domain.Activity, len(input.Activities))
	for i := range input.Activities {
		a := &input.Activities[i]
		originals[a.ID] = a
	}
	for i := range input.Activities {
		a := &input.Activities[i]
		date := a.EffectiveAt.In(loc).Format(time.DateOnly)
		if date < period.From || date > period.To {
			continue
		}
		for j := range a.Effects {
			e := &a.Effects[j]
			if e.AccountID == nil || e.Money == nil || e.Target != domain.EffectTargetAccountValue {
				continue
			}
			d := accounts[*e.AccountID]
			if d == nil {
				continue
			}
			_, closed := d.closes[date]
			if !history.includes(d.account, a.EffectiveAt, closed || gaps[date]) {
				continue
			}
			if e.Money.Currency() != d.account.DefaultCurrency {
				return nil, &domain.Error{Code: domain.ErrIntegrity, Message: "inconsistent debt activity currency"}
			}
			original := a
			if a.Kind == domain.ActivityReversal && a.ReversesActivityID != nil {
				original = originals[*a.ReversesActivityID]
				if original == nil {
					return nil, &domain.Error{Code: domain.ErrIntegrity, Message: "missing debt reversal source"}
				}
			}
			d.legs = append(d.legs, debtLeg{included: !gaps[date], date: date, activity: a, original: original, effect: e})
		}
	}
	books := []WealthReportDebt{{Currency: balances.Household.Currency, Household: true}}
	for _, series := range balances.Currencies {
		books = append(books, WealthReportDebt{Currency: series.Currency})
	}
	totals := make([]debtTotals, len(books))
	for _, d := range accounts {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if len(d.closes) == 0 && (len(d.legs) == 0 || history[d.account.ID] == nil && !domain.AccountEligibleForNetWorth(d.account)) {
			continue
		}
		var parts map[domain.ActivityID]decimal.Decimal
		if d.account.AccountType == domain.TypeCreditCard {
			parts, err = d.cardPrincipal(loc)
			if err != nil {
				return nil, err
			}
		}
		for i := range books {
			if i != 0 && books[i].Currency != d.account.DefaultCurrency.String() {
				continue
			}
			row, err := d.project(input, i == 0, missing, parts, &totals[i])
			if err != nil {
				return nil, err
			}
			books[i].Accounts = append(books[i].Accounts, row)
		}
	}
	var out []WealthReportDebt
	for i, book := range books {
		if len(book.Accounts) == 0 {
			continue
		}
		book.WealthReportDebtFlows, err = totals[i].project(domain.CurrencyCode(book.Currency))
		if err != nil {
			return nil, err
		}
		slices.SortFunc(book.Accounts, func(a, b WealthReportDebtAccount) int {
			return cmp.Or(cmp.Compare(a.AccountName, b.AccountName), cmp.Compare(a.AccountID, b.AccountID))
		})
		out = append(out, book)
	}
	return out, nil
}
