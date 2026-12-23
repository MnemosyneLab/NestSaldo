package sqlite

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportImpactCompaction(t *testing.T) {
	state := reportAnchor{Source: domain.WealthReportSource{Epoch: "synthetic", Revision: 10000}}
	start := time.Date(2024, 1, 1, 0, 0, 0, 0, time.UTC)
	for i := 0; i <= reportImpactLimit; i++ {
		change := reportImpact{After: int64(i), Days: domain.WealthReportImpact{Activity: start.AddDate(0, 0, i).Format(time.DateOnly)}}
		state.Changes = appendReportImpact(state.Changes, change)
	}
	assert := func(revision int64, activity, fx string) {
		t.Helper()
		source := state.Source
		source.Revision = revision
		if got := state.impactSince(source); got != (domain.WealthReportImpact{Activity: activity, FX: fx}) {
			t.Fatalf("revision %d: got %+v", revision, got)
		}
	}
	assert(0, "", "") // no proof for the discarded prefix
	assert(1, "2024-01-02", "")
	state.Changes = appendReportImpact(state.Changes, reportImpact{After: 1000, Days: domain.WealthReportImpact{FX: "2024-05-01"}})
	state.Changes = appendReportImpact(state.Changes, reportImpact{After: 1001, Days: domain.WealthReportImpact{Activity: "2024-01-01"}})
	if len(state.Changes) != 2 || !validReportImpacts(state) {
		t.Fatalf("incorrect compression: %d", len(state.Changes))
	}
	assert(0, "", "")
	assert(2, "2024-01-01", "2024-05-01")
	assert(1000, "2024-01-01", "2024-05-01")
	assert(1001, "2024-01-01", "")
	state.Changes[0].Days.FX = "2024-02-30"
	if validReportImpacts(state) {
		t.Fatal("accepted invalid civil day")
	}
}

func TestAppendReportImpactDoesNotAliasInputSlice(t *testing.T) {
	orig := make([]reportImpact, 1, 4)
	orig[0] = reportImpact{After: 1, Days: domain.WealthReportImpact{Activity: "2024-05-10"}}
	next := reportImpact{After: 2, Days: domain.WealthReportImpact{Activity: "2024-01-01"}}
	out := appendReportImpact(orig, next)
	if orig[0].Days.Activity != "2024-05-10" {
		t.Fatalf("appendReportImpact mutated input slice: got %+v", orig[0])
	}
	if len(out) != 1 || out[0].After != 1 || out[0].Days.Activity != "2024-01-01" {
		t.Fatalf("unexpected merged output: %+v", out)
	}
}
