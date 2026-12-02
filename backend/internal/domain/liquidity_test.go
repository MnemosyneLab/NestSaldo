package domain

import (
	"testing"
	"time"

	"github.com/shopspring/decimal"
)

func mustTestMoney(t *testing.T, amount, currency string) Money {
	t.Helper()
	money, err := ParseMoney(amount, CurrencyCode(currency))
	if err != nil {
		t.Fatalf("ParseMoney(%s, %s): %v", amount, currency, err)
	}
	return money
}

func moneyPtr(t *testing.T, amount, currency string) *Money {
	t.Helper()
	money := mustTestMoney(t, amount, currency)
	return &money
}

func intPtr(value int) *int { return &value }

func dayBasisPtr(value DayBasis) *DayBasis { return &value }

func datePtr(value string) *string { return &value }

func TestWeekdaySettlementAndDSTCalendar(t *testing.T) {
	got, err := SettlementReceiptOn("2026-09-18", 2, DayBasisWeekdays)
	if err != nil {
		t.Fatal(err)
	}
	if got != "2026-09-22" {
		t.Fatalf("Friday+2 weekdays = %s, want 2026-09-22", got)
	}
	same, err := SettlementReceiptOn("2026-09-18", 0, DayBasisWeekdays)
	if err != nil {
		t.Fatal(err)
	}
	if same != "2026-09-18" {
		t.Fatalf("+0 = %s, want Friday", same)
	}
	asOf := time.Date(2026, 3, 8, 12, 0, 0, 0, time.UTC)
	local, zone, err := LocalCivilDate(asOf, "America/New_York")
	if err != nil {
		t.Fatal(err)
	}
	if local != "2026-03-08" || zone != "America/New_York" {
		t.Fatalf("local = %s %s", local, zone)
	}
	plus7, err := AddCalendarDays(local, 7)
	if err != nil {
		t.Fatal(err)
	}
	if plus7 != "2026-03-15" {
		t.Fatalf("+7 calendar days across DST = %s, want 2026-03-15", plus7)
	}
	leap, err := AddCalendarDays("2024-02-28", 1)
	if err != nil {
		t.Fatal(err)
	}
	if leap != "2024-02-29" {
		t.Fatalf("leap day = %s", leap)
	}
	month, err := AddCalendarDays("2026-01-31", 1)
	if err != nil {
		t.Fatal(err)
	}
	if month != "2026-02-01" {
		t.Fatalf("month boundary = %s", month)
	}
}

func TestSimpleInterestFixtureD(t *testing.T) {
	rate, err := ParseAnnualRatePercent("10")
	if err != nil {
		t.Fatal(err)
	}
	act365, err := SimpleInterest(mustTestMoney(t, "36500", "USD"), rate, 10, 365)
	if err != nil {
		t.Fatal(err)
	}
	if act365.CanonicalAmount() != "100" {
		t.Fatalf("ACT/365 interest = %s, want 100", act365.CanonicalAmount())
	}
	act360, err := SimpleInterest(mustTestMoney(t, "36000", "USD"), rate, 10, 360)
	if err != nil {
		t.Fatal(err)
	}
	if act360.CanonicalAmount() != "100" {
		t.Fatalf("ACT/360 interest = %s, want 100", act360.CanonicalAmount())
	}
	contract := ProductContract{
		Kind: ProductTermDeposit, Currency: "USD", Principal: mustTestMoney(t, "36500", "USD"),
		StartOn: "2026-01-01", MaturityOn: datePtr("2026-01-11"), InterestMode: InterestSimpleAct365,
		AnnualRate: &rate, InterestPaidThroughOn: datePtr("2026-01-06"), State: ProductStateOpen,
		HouseholdID: NewHouseholdID(), AccountID: NewAccountID(), HoldingID: NewHoldingID(), InstrumentID: NewInstrumentID(),
		ID: NewProductContractID(), Name: "D", OpenedOperationID: NewProductOperationID(), Revision: 1,
		CreatedAt: time.Now(), UpdatedAt: time.Now(),
	}
	remaining, err := contract.EstimatedUnpaidMaturityInterest()
	if err != nil {
		t.Fatal(err)
	}
	if remaining.CanonicalAmount() != "50" {
		t.Fatalf("remaining interest = %s, want 50", remaining.CanonicalAmount())
	}
	if _, err := ParseAnnualRateRatio("1.1"); err == nil {
		t.Fatal("expected ratio > 1 to fail")
	}
	if _, err := NewAnnualRate(decimal.RequireFromString("0.123456789")); err == nil {
		t.Fatal("expected more than 8 fractional digits to fail")
	}
	fromPercent, err := ParseAnnualRatePercent("2.5")
	if err != nil {
		t.Fatal(err)
	}
	if fromPercent.Canonical() != "0.025" {
		t.Fatalf("2.5%% = %s, want 0.025", fromPercent.Canonical())
	}
}

func TestProductContractRejectsInconsistentDates(t *testing.T) {
	rate, err := ParseAnnualRatePercent("2.5")
	if err != nil {
		t.Fatal(err)
	}
	input := ProductContractInput{
		HouseholdID: NewHouseholdID(), AccountID: NewAccountID(), HoldingID: NewHoldingID(), InstrumentID: NewInstrumentID(),
		Kind: ProductTermDeposit, Name: "Bad", Currency: "USD", Principal: mustTestMoney(t, "1000", "USD"),
		StartOn: "2026-09-20", MaturityOn: datePtr("2026-09-20"), InterestMode: InterestSimpleAct365, AnnualRate: &rate,
		InterestPaidThroughOn: datePtr("2026-09-20"), State: ProductStateOpen, OpenedOperationID: NewProductOperationID(), Revision: 1,
	}
	if _, err := NewProductContract(input, time.Now()); err == nil {
		t.Fatal("expected maturity_on <= start_on to fail")
	}
}
