package domain

import (
	"testing"

	"github.com/shopspring/decimal"
)

func TestProductReceiptNetsFeeBeforeDisplayRounding(t *testing.T) {
	for _, raw := range []string{"1.00004", "0.00004", "915.80996703"} {
		t.Run(raw, func(t *testing.T) {
			_, source := upcomingFixture(t)
			exact := decimal.RequireFromString(raw)
			gross, err := NewMoney(exact, "USD")
			if err != nil {
				t.Fatal(err)
			}
			fee := mustTestMoney(t, "0.0001", "USD")
			source.CurrentNativeAmount = raw
			got, unknown, exceeds, err := productReceiptNet(source, "current_value", gross, &fee)
			want, _ := NewMoney(decimal.Max(decimal.Zero, exact.Sub(fee.Amount())), "USD")
			if err != nil || unknown || exceeds != exact.LessThan(fee.Amount()) || got == nil || !got.Amount().Equal(want.Amount()) {
				t.Fatalf("net=%v want=%v unknown=%t exceeds=%t err=%v", got, want, unknown, exceeds, err)
			}
		})
	}
}

func TestExactReciprocalQuoteKeepsWholeAmount(t *testing.T) {
	rate, _ := ParseFxRate("7")
	quote := FXQuote{BaseCurrency: "CNY", QuoteCurrency: "USD", Rate: rate}
	amount := decimal.RequireFromString("999999999999.9999")
	converted, err := ConvertFXAmount(amount, "USD", "CNY", quote)
	if err != nil {
		t.Fatal(err)
	}
	projection, err := NewMoney(converted, "CNY")
	if err != nil || projection.CanonicalAmount() != "142857142857.1428" {
		t.Fatalf("valuation projection = %v err=%v", projection.CanonicalAmount(), err)
	}
}
