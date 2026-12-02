package domain

import "github.com/shopspring/decimal"

func productReceiptNet(source LiquiditySource, basis string, gross Money, fee *Money) (*Money, bool, bool, error) {
	exact := gross.Amount()
	if basis == "current_value" && source.CurrentNativeAmount != "" {
		value, err := decimal.NewFromString(source.CurrentNativeAmount)
		if err != nil {
			return nil, false, false, err
		}
		exact = value
	}
	if fee == nil || fee.Currency() != gross.Currency() {
		return nil, true, false, nil
	}
	diff := exact.Sub(fee.Amount())
	exceeds := diff.IsNegative()
	if exceeds {
		diff = decimal.Zero
	}
	net, err := NewMoney(diff, gross.Currency())
	if err != nil {
		return nil, false, exceeds, err
	}
	return &net, false, exceeds, nil
}
