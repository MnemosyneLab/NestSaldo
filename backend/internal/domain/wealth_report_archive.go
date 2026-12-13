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

// WealthReportRecord omits Content on list reads. Versions is newest first.
// Changed is only set by publication when it actually created a new version.
type WealthReportRecord struct {
	Key         string
	Version     int
	Versions    []int
	GeneratedAt time.Time
	VerifiedAt  time.Time
	Stale       bool
	Changed     bool
	Summary     []byte
	Content     []byte
}
