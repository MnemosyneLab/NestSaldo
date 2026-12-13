package domain

import "time"

// WealthReportSource identifies the financial inputs captured before computing
// a closed-period report. A restored ledger has a new tracking epoch, even
// when the household and revision in its backup match the previous ledger.
type WealthReportSource struct {
	HouseholdID HouseholdID `json:"householdId"`
	Epoch       string      `json:"epoch"`
	Revision    int64       `json:"revision"`
}

// WealthReportCandidate carries deterministic JSON from the report service.
// Key identifies the nominal period and its calendar rule. Timestamps and
// revision counters stay outside the content used for version comparison.
type WealthReportCandidate struct {
	Source      WealthReportSource
	Key         string
	Summary     []byte
	Content     []byte
	GeneratedAt time.Time
}

// WealthReportImpact is a lower bound per change type, in ledger civil days.
// All empty on a stale report means the affected range could not be proven.
type WealthReportImpact struct {
	Activity  string `json:"activity,omitempty"`
	Valuation string `json:"valuation,omitempty"`
	Price     string `json:"price,omitempty"`
	FX        string `json:"fx,omitempty"`
}

// WealthReportRecord omits Content on list reads. Versions is newest first.
// Changed is only set by publication when it actually created a new version.
type WealthReportRecord struct {
	Key         string
	Version     int
	Versions    []int
	GeneratedAt time.Time
	VerifiedAt  time.Time
	Stale       bool
	Impact      WealthReportImpact
	Changed     bool
	Summary     []byte
	Content     []byte
}
