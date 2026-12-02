package domain

import "testing"

func TestProductScheduleKeepsUnknownLagAndOverrides(t *testing.T) {
	_, source := upcomingFixture(t)
	source.Contract.MaturityOn = nil
	source.ExplicitPolicy.SettlementDays = nil
	state, err := ProductAvailabilityState(*source.Contract, *source.ExplicitPolicy, "2026-10-11")
	if err != nil || state != ProductDisplayLocked {
		t.Fatalf("future unlock with unknown lag: %s, %v", state, err)
	}
	source.ExplicitPolicy.AccessKind = AccessOnRequest
	source.ExplicitPolicy.UnlockOn = nil
	source.ExplicitPolicy.ReceiptOnOverride = datePtr("2026-10-10")
	state, err = ProductAvailabilityState(*source.Contract, *source.ExplicitPolicy, "2026-10-11")
	if err != nil || state != ProductDisplayDueUnconfirmed {
		t.Fatalf("unconfirmed receipt override: %s, %v", state, err)
	}
}
