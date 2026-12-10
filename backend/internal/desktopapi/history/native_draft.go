package history

import "github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"

// Take editable facts from audit evidence. A value update stores an absolute
// target in the recorded endpoints and a relative change in its effects.
func nativeChangeDraft(activity domain.Activity) *ChangeCommandRequest {
	if activity.ProductContext != nil ||
		(activity.DividendDetail != nil && activity.Kind != domain.ActivityCashDividend) {
		return nil
	}
	effect := func(role domain.EffectRole) domain.ActivityEffect {
		for _, item := range activity.Effects {
			if item.Role == role {
				return item
			}
		}
		return domain.ActivityEffect{}
	}
	request := ChangeCommandRequest{Note: activity.Note, Reason: string(activity.Reason)}
	if isCardReason(request.Reason) && activity.Kind != domain.ActivityCashIn && activity.Kind != domain.ActivityCashOut {
		return nil
	}
	switch activity.Kind {
	case domain.ActivityCashIn, domain.ActivityCashOut:
		request.Kind = ChangeMoneyAdded
		if activity.Kind == domain.ActivityCashOut {
			request.Kind = ChangeMoneyRemoved
		}
		entry := effect(domain.EffectRoleAmount)
		if isCardReason(request.Reason) {
			purchase := activity.Reason == domain.ReasonCardPurchase
			expectedDirection := domain.EffectRemoved
			if purchase {
				expectedDirection = domain.EffectAdded
			}
			if purchase != (activity.Kind == domain.ActivityCashIn) || len(activity.Effects) != 1 ||
				entry.Target != domain.EffectTargetAccountValue || entry.Direction != expectedDirection ||
				entry.AccountID == nil || entry.Money == nil {
				return nil
			}
		}
		request.AccountID, request.Amount, request.Currency = cashEffect(entry)
	case domain.ActivityCashTransfer:
		request.Kind = ChangeCashTransfer
		request.FromAccountID, request.Sent, request.SentCurrency = cashEffect(effect(domain.EffectRoleTransferFrom))
		request.ToAccountID, request.Received, request.ReceivedCurrency = cashEffect(effect(domain.EffectRoleTransferTo))
		_, request.Fee, request.FeeCurrency = cashEffect(effect(domain.EffectRoleFee))
	case domain.ActivityFXConversion:
		request.Kind = ChangeFXConversion
		request.AccountID, request.Sold, request.SoldCurrency = cashEffect(effect(domain.EffectRoleTransferFrom))
		_, request.Bought, request.BoughtCurrency = cashEffect(effect(domain.EffectRoleTransferTo))
		_, request.Fee, request.FeeCurrency = cashEffect(effect(domain.EffectRoleFee))
	case domain.ActivityBuy, domain.ActivitySell:
		trade := activity.TradeDetail
		if trade == nil {
			return nil
		}
		request.Kind, request.Side = ChangeTrade, string(trade.Side)
		request.SettlementAccountID, _, _ = cashEffect(effect(domain.EffectRolePrincipal))
		request.HoldingID, request.InstrumentID = trade.HoldingID.String(), trade.InstrumentID.String()
		request.Quantity, request.Gross, request.GrossCurrency = trade.Quantity.Canonical(), trade.Gross.CanonicalAmount(), trade.Gross.Currency().String()
		if trade.Fee != nil {
			request.Fee, request.FeeCurrency = trade.Fee.CanonicalAmount(), trade.Fee.Currency().String()
		}
	case domain.ActivityCashDividend:
		dividend := activity.DividendDetail
		if dividend == nil {
			return nil
		}
		request.Kind, request.HoldingID = ChangeCashDividend, dividend.HoldingID.String()
		request.Amount, request.Currency = dividend.Amount.CanonicalAmount(), dividend.Amount.Currency().String()
	case domain.ActivityPositionTransfer:
		from, to := effect(domain.EffectRoleTransferFrom), effect(domain.EffectRoleTransferTo)
		if from.HoldingID != nil && from.Quantity != nil && to.HoldingID != nil {
			request.Kind, request.FromHoldingID, request.ToHoldingID = ChangePositionTransfer, from.HoldingID.String(), to.HoldingID.String()
			request.Quantity = from.Quantity.Canonical()
		} else {
			adjustment := effect(domain.EffectRoleQuantity)
			if adjustment.HoldingID == nil || adjustment.Quantity == nil {
				return nil
			}
			request.Kind, request.HoldingID = ChangePositionAdjustment, adjustment.HoldingID.String()
			request.Quantity, request.Added = adjustment.Quantity.Canonical(), adjustment.Direction == domain.EffectAdded
			if adjustment.CostUnitPrice != nil {
				request.UnitCost = adjustment.CostUnitPrice.Canonical()
			}
		}
	case domain.ActivityValueUpdate:
		request.Kind = ChangeValueUpdate
		request.AccountID, _, request.NewValueCurrency = cashEffect(effect(domain.EffectRoleAmount))
		for _, value := range activity.Resulting {
			if value.Target == domain.EffectTargetAccountValue && value.AccountID != nil &&
				(request.AccountID == "" || request.AccountID == value.AccountID.String()) {
				request.AccountID, request.NewValue, request.NewValueCurrency = value.AccountID.String(), value.Amount, value.Currency.String()
				break
			}
		}
	case domain.ActivityDebtDraw, domain.ActivityDebtPayment:
		request.Kind = ChangeDebtDraw
		if activity.Kind == domain.ActivityDebtPayment {
			request.Kind = ChangeDebtPayment
			_, request.InterestOrFee, request.InterestOrFeeCurrency = cashEffect(effect(domain.EffectRoleFee))
		} else if effect(domain.EffectRoleDebt).Classification == domain.ClassificationInternalTransfer {
			request.Kind = ChangeCardOverpaymentReturn
			_, request.Fee, request.FeeCurrency = cashEffect(effect(domain.EffectRoleFee))
		}
		request.DebtAccountID, request.Principal, request.PrincipalCurrency = cashEffect(effect(domain.EffectRoleDebt))
		request.CashAccountID, _, _ = cashEffect(effect(domain.EffectRolePrincipal))
	default:
		return nil
	}
	return &request
}

func cashEffect(effect domain.ActivityEffect) (accountID, amount, currency string) {
	if effect.AccountID != nil {
		accountID = effect.AccountID.String()
	}
	if effect.Money != nil {
		amount, currency = effect.Money.CanonicalAmount(), effect.Money.Currency().String()
	}
	return accountID, amount, currency
}
