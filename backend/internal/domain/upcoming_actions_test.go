package domain

import (
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
	"math/rand"
	"reflect"
	"testing"
	"time"
)

type upcomingTestQuery struct {
	AsOf         time.Time
	Timezone     string
	BaseCurrency CurrencyCode
}

func upcomingFixture(t *testing.T) (upcomingTestQuery, LiquiditySource) {
	t.Helper()
	q := upcomingTestQuery{AsOf: time.Date(2026, 10, 11, 4, 0, 0, 0, time.UTC), Timezone: "Asia/Shanghai", BaseCurrency: "USD"}
	account, holding, household := NewAccountID(), NewHoldingID(), NewHouseholdID()
	ref := HoldingSourceRef(account, holding)
	product := ProductContract{ID: NewProductContractID(), AccountID: account, HoldingID: holding, HouseholdID: household,
		Name: "Test locked product", Kind: ProductLockedProduct, StartOn: "2026-09-11", MaturityOn: datePtr("2026-10-15"),
		Currency: "USD", Principal: mustTestMoney(t, "1000", "USD"), State: ProductStateOpen, InterestMode: InterestNone}
	policy := LiquidityPolicy{ID: NewLiquidityPolicyID(), HouseholdID: household, Source: ref,
		AccessKind: AccessOnDate, UnlockOn: product.MaturityOn, SettlementDays: intPtr(0), DayBasis: dayBasisPtr(DayBasisCalendar),
		NormalExitFee: moneyPtr(t, "0", "USD"), EarlyKind: EarlyNotAllowed, Revision: 1, CreatedAt: q.AsOf, UpdatedAt: q.AsOf}
	return q, LiquiditySource{Ref: ref, AccountID: account, ProductID: &product.ID, DisplayName: product.Name,
		NativeCurrency: "USD", CurrentNativeValue: moneyPtr(t, "1000", "USD"), Managed: true, Contract: &product, ExplicitPolicy: &policy}
}

func projectUpcoming(t *testing.T, q upcomingTestQuery, sources []LiquiditySource) UpcomingActions {
	t.Helper()
	out, e := ProjectUpcomingActions(q.AsOf, q.Timezone, q.BaseCurrency, sources, nil)
	if e != nil {
		t.Fatal(e)
	}
	return out
}
func TestUpcomingSchedulePhases(t *testing.T) {
	cases := []struct {
		name    string
		m, u, r *string
		access  AccessKind
		days    *int
		today   string
		phase   string
		count   int
	}{
		{"today", datePtr("2026-10-11"), datePtr("2026-10-11"), nil, AccessOnDate, intPtr(2), "2026-10-11", "today", 1},
		{"end inclusive", datePtr("2026-11-10"), datePtr("2026-11-10"), nil, AccessOnDate, intPtr(2), "2026-10-11", "upcoming", 1},
		{"outside", datePtr("2026-11-11"), datePtr("2026-11-11"), nil, AccessOnDate, intPtr(2), "2026-10-11", "", 0},
		{"waiting", datePtr("2026-10-10"), datePtr("2026-10-10"), nil, AccessOnDate, intPtr(3), "2026-10-11", "awaiting_receipt", 1},
		{"waiting beyond E", datePtr("2026-10-10"), datePtr("2026-10-10"), datePtr("2027-01-10"), AccessOnDate, intPtr(3), "2026-10-11", "awaiting_receipt", 1},
		{"due today", datePtr("2026-10-09"), datePtr("2026-10-09"), nil, AccessOnDate, intPtr(2), "2026-10-11", "receipt_due", 1},
		{"overdue months", datePtr("2026-01-09"), datePtr("2026-01-09"), nil, AccessOnDate, intPtr(2), "2026-10-11", "receipt_due", 1},
		{"blocked overdue", datePtr("2026-01-09"), datePtr("2026-01-09"), nil, AccessOnDate, nil, "2026-10-11", "blocked", 1},
		{"blocked upcoming", datePtr("2026-10-15"), datePtr("2026-10-15"), nil, AccessUnknown, nil, "2026-10-11", "blocked", 1},
		{"unknown override", datePtr("2026-10-09"), nil, datePtr("2026-10-10"), AccessUnknown, intPtr(0), "2026-10-11", "blocked", 1},
		{"unknown no maturity override", nil, nil, datePtr("2026-10-10"), AccessUnknown, intPtr(0), "2026-10-11", "", 0},
		{"unlock rolling", nil, datePtr("2026-10-15"), nil, AccessOnDate, intPtr(2), "2026-10-11", "upcoming", 1},
		{"past unlock", nil, datePtr("2026-09-15"), nil, AccessOnDate, intPtr(2), "2026-10-11", "eligible", 1},
		{"unlock today override", nil, datePtr("2026-10-11"), datePtr("2026-10-19"), AccessOnDate, intPtr(2), "2026-10-11", "today", 1},
		{"past unlock override beyond E", nil, datePtr("2026-10-10"), datePtr("2027-01-10"), AccessOnDate, intPtr(2), "2026-10-11", "scheduled_receipt", 1},
		{"override only", nil, nil, datePtr("2026-11-10"), AccessOnRequest, intPtr(2), "2026-10-11", "scheduled_receipt", 1},
		{"override outside", nil, nil, datePtr("2026-11-11"), AccessOnRequest, intPtr(2), "2026-10-11", "", 0},
		{"override due", nil, nil, datePtr("2026-10-10"), AccessOnRequest, intPtr(2), "2026-10-11", "receipt_due", 1},
		{"maturity beats early unlock", datePtr("2026-11-10"), datePtr("2026-10-11"), nil, AccessOnRequest, intPtr(2), "2026-10-11", "upcoming", 1},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			q, s := upcomingFixture(t)
			q.AsOf, _ = time.Parse(time.RFC3339, c.today+"T04:00:00Z")
			s.Contract.MaturityOn = c.m
			s.ExplicitPolicy.UnlockOn = c.u
			s.ExplicitPolicy.ReceiptOnOverride = c.r
			s.ExplicitPolicy.AccessKind = c.access
			s.ExplicitPolicy.SettlementDays = c.days
			got := projectUpcoming(t, q, []LiquiditySource{s})
			if len(got.Items) != c.count {
				t.Fatalf("items=%+v", got.Items)
			}
			if c.count == 1 && got.Items[0].Phase != c.phase {
				t.Fatalf("phase=%s want %s", got.Items[0].Phase, c.phase)
			}
			if got.Counts.Total != got.Counts.Attention+got.Counts.Scheduled {
				t.Fatal("attention and scheduled do not sum to total")
			}
			if c.name == "blocked overdue" && (got.Counts.Attention != 1 || got.Counts.Scheduled != 0) {
				t.Fatalf("past blocked item missing from attention: %+v", got.Counts)
			}
			if c.phase == "blocked" && got.Completeness != StatusPartial {
				t.Fatal("blocked data marked complete")
			}
		})
	}
}
func TestUpcomingScopeAndAmounts(t *testing.T) {
	for _, test := range []string{"excluded", "archived", "closed", "cancelled", "zero_quantity", "zero_amount", "unknown_amount", "unknown_fee", "missing_policy", "ordinary_default", "legacy_unlock", "not_net_worth"} {
		t.Run(test, func(t *testing.T) {
			q, s := upcomingFixture(t)
			want := 1
			switch test {
			case "excluded":
				s.ExplicitPolicy.AccessKind = AccessExcluded
				want = 0
			case "archived":
				s.Archived = true
				want = 0
			case "closed":
				s.Contract.State = ProductStateSettled
				want = 0
			case "cancelled":
				s.Contract.State = ProductStateCancelled
				want = 0
			case "zero_quantity":
				s.QuantityZero = true
				want = 0
			case "zero_amount":
				s.CurrentNativeValue = moneyPtr(t, "0", "USD")
			case "unknown_amount":
				s.CurrentNativeValue = nil
			case "unknown_fee":
				s.ExplicitPolicy.NormalExitFee = nil
			case "missing_policy":
				s.ExplicitPolicy = nil
			case "ordinary_default":
				s.Managed = false
				s.Contract = nil
				s.ProductID = nil
				s.ExplicitPolicy = nil
				want = 0
			case "legacy_unlock":
				s.Managed = false
				s.Contract = nil
				s.ProductID = nil
				want = 0
			case "not_net_worth":
				s.IncludeInNetWorth = false
			}
			got := projectUpcoming(t, q, []LiquiditySource{s})
			if len(got.Items) != want {
				t.Fatalf("items=%+v", got.Items)
			}
			if test == "excluded" && (got.Completeness != StatusComplete || len(got.DataChecks) != 1 || got.DataChecks[0].Category != "scope_note") {
				t.Fatalf("excluded=%+v", got)
			}
			if test == "unknown_amount" || test == "unknown_fee" {
				if got.Completeness != StatusPartial || got.Items[0].Amount != nil || got.Counts.DataChecks != 0 {
					t.Fatalf("unknown=%+v", got)
				}
			}
			if test == "zero_amount" && got.Items[0].Amount == nil {
				t.Fatal("known zero hidden")
			}
		})
	}
}
func TestUpcomingDeterminismAndIdentity(t *testing.T) {
	q, firstSource := upcomingFixture(t)
	_, secondSource := upcomingFixture(t)
	_, thirdSource := upcomingFixture(t)
	ss := []LiquiditySource{firstSource, secondSource, thirdSource}
	before, _ := jsoncodec.Marshal(ss)
	a := projectUpcoming(t, q, ss)
	after, _ := jsoncodec.Marshal(ss)
	if string(before) != string(after) {
		t.Fatal("mutated input")
	}
	rng := rand.New(rand.NewSource(7))
	for k := 0; k < 20; k++ {
		rng.Shuffle(len(ss), func(i, j int) { ss[i], ss[j] = ss[j], ss[i] })
		b := projectUpcoming(t, q, ss)
		if !reflect.DeepEqual(a, b) {
			t.Fatalf("unstable iteration %d", k)
		}
	}
	q, s := upcomingFixture(t)
	first := projectUpcoming(t, q, []LiquiditySource{s}).Items[0]
	s.DisplayName = "renamed"
	s.Contract.Name = "new"
	s.CurrentNativeValue = moneyPtr(t, "999", "USD")
	s.ExplicitPolicy.Revision++
	s.ExplicitPolicy.SettlementDays = intPtr(2)
	second := projectUpcoming(t, q, []LiquiditySource{s}).Items[0]
	if first.ID != second.ID || first.OccurrenceKey != second.OccurrenceKey {
		t.Fatal("non-date edit replaced identity")
	}
	s.Contract.MaturityOn = datePtr("2026-10-16")
	third := projectUpcoming(t, q, []LiquiditySource{s}).Items[0]
	if third.ID != first.ID || third.OccurrenceKey == first.OccurrenceKey {
		t.Fatal("date identity contract")
	}
	q.AsOf = time.Date(2026, 10, 18, 4, 0, 0, 0, time.UTC)
	fourth := projectUpcoming(t, q, []LiquiditySource{s}).Items[0]
	if fourth.ID != third.ID || fourth.OccurrenceKey != third.OccurrenceKey || fourth.Phase != "receipt_due" {
		t.Fatal("phase replaced occurrence")
	}
}
func TestUpcomingCivilWindow(t *testing.T) {
	for _, c := range []struct{ instant, zone, start, end string }{{"2026-12-31T20:00:00Z", "Asia/Shanghai", "2027-01-01", "2027-01-31"}, {"2028-02-28T23:00:00Z", "UTC", "2028-02-28", "2028-03-29"}, {"2026-03-08T06:59:00Z", "America/New_York", "2026-03-08", "2026-04-07"}} {
		q, s := upcomingFixture(t)
		q.AsOf, _ = time.Parse(time.RFC3339, c.instant)
		q.Timezone = c.zone
		s.Contract.MaturityOn = datePtr(c.end)
		s.ExplicitPolicy.UnlockOn = datePtr(c.end)
		got := projectUpcoming(t, q, []LiquiditySource{s})
		if got.WindowStartOn != c.start || got.WindowEndOn != c.end || len(got.Items) != 1 {
			t.Fatalf("window=%+v", got)
		}
	}
}

func TestUpcomingWeekdayAndRollingReceiptEvidence(t *testing.T) {
	q, s := upcomingFixture(t)
	s.Contract.MaturityOn = nil
	s.ExplicitPolicy.UnlockOn = datePtr("2026-10-16")
	s.ExplicitPolicy.SettlementDays = intPtr(2)
	s.ExplicitPolicy.DayBasis = dayBasisPtr(DayBasisWeekdays)
	first := projectUpcoming(t, q, []LiquiditySource{s}).Items[0]
	if *first.EstimatedReceiptOn != "2026-10-20" || first.ReceiptBasis != "request_on_eligible_date" {
		t.Fatalf("receipt=%+v", first)
	}
	q.AsOf = time.Date(2026, 10, 17, 4, 0, 0, 0, time.UTC)
	second := projectUpcoming(t, q, []LiquiditySource{s}).Items[0]
	if second.Phase != "eligible" || second.ReceiptBasis != "request_today" || first.OccurrenceKey != second.OccurrenceKey {
		t.Fatal("rolling estimate became scheduled receipt")
	}
	s.ExplicitPolicy.UnlockOn = datePtr("2026-10-17")
	s.ExplicitPolicy.SettlementDays = intPtr(0)
	third := projectUpcoming(t, q, []LiquiditySource{s}).Items[0]
	if *third.EstimatedReceiptOn != "2026-10-17" || third.Phase != "today" {
		t.Fatal("T+0 weekend moved")
	}
}
func TestUpcomingExcludedDatesRemainVisible(t *testing.T) {
	q, s := upcomingFixture(t)
	s.ExplicitPolicy.AccessKind = AccessExcluded
	got := projectUpcoming(t, q, []LiquiditySource{s})
	if len(got.DataChecks) != 1 || got.DataChecks[0].AnchorOn == nil || *got.DataChecks[0].AnchorOn != "2026-10-15" || got.Completeness != StatusComplete {
		t.Fatalf("scope=%+v", got)
	}
	check := got.DataChecks[0]
	if check.Target.Kind != "product" || len(check.Targets) != 1 {
		t.Fatalf("product target lost: %+v", check)
	}
}
func TestUpcomingOrdinaryOverrideWithoutUnlockHasNoAction(t *testing.T) {
	q, s := upcomingFixture(t)
	s.Managed = false
	s.Contract = nil
	s.ProductID = nil
	s.ExplicitPolicy.AccessKind = AccessOnRequest
	s.ExplicitPolicy.UnlockOn = nil
	s.ExplicitPolicy.ReceiptOnOverride = datePtr("2026-10-05")
	got := projectUpcoming(t, q, []LiquiditySource{s})
	if len(got.Items) != 0 || got.Counts.ReceiptDue != 0 {
		t.Fatalf("ordinary override invented action: %+v", got)
	}
}
