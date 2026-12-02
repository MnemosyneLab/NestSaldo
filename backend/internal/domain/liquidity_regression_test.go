package domain

import "testing"

func TestProductScheduleOnRequestAndUnknownAccess(t *testing.T) {
	_, source := upcomingFixture(t)
	source.Contract.MaturityOn = nil
	source.ExplicitPolicy.UnlockOn = nil
	for _, test := range []struct {
		access  AccessKind
		display ProductDisplayState
	}{
		{AccessOnRequest, ProductDisplayRedeemable},
		{AccessUnknown, ProductDisplayNeedsInfo},
	} {
		source.ExplicitPolicy.AccessKind = test.access
		state, err := ProductAvailabilityState(*source.Contract, *source.ExplicitPolicy, "2026-10-11")
		if err != nil || state != test.display {
			t.Fatalf("access=%s state=%s err=%v", test.access, state, err)
		}
	}
}

func TestProductScheduleDoesNotRollFixedReceiptForward(t *testing.T) {
	_, source := upcomingFixture(t)
	source.Contract.MaturityOn = datePtr("2026-10-01")
	source.ExplicitPolicy.UnlockOn = source.Contract.MaturityOn
	source.ExplicitPolicy.SettlementDays = intPtr(2)
	loaded, err := evaluateProductSchedule("2026-10-11", source)
	if err != nil || !loaded.DueUnconfirmed || *loaded.NormalRoute.ReceiptOn != "2026-10-03" {
		t.Fatalf("scheduled receipt shifted: %+v err=%v", loaded, err)
	}
}
