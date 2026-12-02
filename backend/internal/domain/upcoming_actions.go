package domain

import (
	"crypto/sha256"
	"encoding/hex"
	"sort"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
)

// UpcomingActions is an ephemeral projection. It has no completion or write state.
type UpcomingActions struct {
	AsOf                                            time.Time
	LocalDate, Timezone, WindowStartOn, WindowEndOn string
	BaseCurrency                                    CurrencyCode
	Completeness                                    CompletenessStatus
	Counts                                          UpcomingCounts
	Items                                           []UpcomingAction
	DataChecks                                      []UpcomingDataCheck
	ScopeWarnings                                   []string
}
type UpcomingCounts struct{ Total, Attention, ReceiptDue, Scheduled, Eligible, DataChecks, ScopeNotes int }
type UpcomingTarget struct {
	Kind      string
	ProductID *ProductContractID
	SourceRef *LiquiditySourceRef
}
type UpcomingAction struct {
	ID, OccurrenceKey, Kind, Phase, Group                   string
	Priority                                                int
	SortOn                                                  *string
	AccountID                                               AccountID
	AccountName                                             *string
	ProductID                                               *ProductContractID
	ProductKind                                             *ProductKind
	SourceKey                                               string
	SourceRef                                               *LiquiditySourceRef
	ReservationIDs, ReservationLabels                       []string
	DisplayName, AnchorKind                                 string
	AnchorOn, MaturityOn, EligibilityOn, EstimatedReceiptOn *string
	ReceiptBasis                                            string
	Amount                                                  *Money
	AmountRole, AmountStatus                                string
	ReasonCodes, Assumptions                                []string
	PrimaryTarget                                           UpcomingTarget
	Targets                                                 []UpcomingTarget
	DaysFromToday                                           *int
	PolicyRevision                                          int
}
type UpcomingDataCheck struct {
	ID, SourceKey, Category string
	ProductID               *ProductContractID
	DisplayName             string
	ReasonCodes             []string
	RelatedActionID         *string
	AnchorOn                *string
	Target                  UpcomingTarget
	Targets                 []UpcomingTarget
}

// ProjectUpcomingActions classifies normal receipt schedules for managed products.
// All facts come from the same read, with no totals, early-route comparison, or write.
func ProjectUpcomingActions(asOf time.Time, timezone string, base CurrencyCode, sources []LiquiditySource, accounts []AccountRecord) (UpcomingActions, error) {
	today, zone, err := LocalCivilDate(asOf, timezone)
	if err != nil {
		return UpcomingActions{}, err
	}
	end, err := AddCalendarDays(today, 30)
	if err != nil {
		return UpcomingActions{}, err
	}
	out := UpcomingActions{AsOf: asOf, LocalDate: today, Timezone: zone,
		WindowStartOn: today, WindowEndOn: end, BaseCurrency: base, Completeness: StatusComplete,
		Items: []UpcomingAction{}, DataChecks: []UpcomingDataCheck{}, ScopeWarnings: []string{"normal_routes_only"}}
	accountNames := make(map[AccountID]string, len(accounts))
	for _, record := range accounts {
		accountNames[record.Account.ID] = record.Account.Name
	}
	checks := make(map[string]UpcomingDataCheck)
	actionBySource := make(map[string]int)
	addCheck := func(s LiquiditySourceResult, category string, reasons []string, anchor *string, target UpcomingTarget) {
		if len(reasons) == 0 {
			return
		}
		id := "ua1/check/" + s.SourceKey + "/" + category
		c := checks[id]
		c.ID = id
		c.SourceKey = s.SourceKey
		c.Category = category
		c.ProductID = s.ProductID
		c.DisplayName = s.DisplayName
		if c.Target.Kind == "" {
			c.Target = target
		}
		c.Targets = appendUpcomingTarget(c.Targets, target)
		c.ReasonCodes = upcomingStrings(append(c.ReasonCodes, reasons...))
		if anchor != nil {
			c.AnchorOn = anchor
		}
		checks[id] = c
		if category == "data_issue" {
			out.Completeness = StatusPartial
		}
	}
	for _, r := range sources {
		if !r.Managed || r.Contract == nil {
			continue
		}
		s, err := evaluateSource(LiquidityQuery{}, today, nil, r, Money{}, nil)
		if err != nil {
			return UpcomingActions{}, err
		}
		id := r.Contract.ID
		target := UpcomingTarget{Kind: "product", ProductID: &id}
		// Archive/liability/quantity exclusions cannot be bypassed by contractual dates.
		if r.Archived || r.Liability || r.QuantityZero {
			if r.QuantityZero && r.Contract != nil && r.Contract.State == ProductStateOpen {
				addCheck(s, "data_issue", []string{"invalid_product_quantity"}, nil, UpcomingTarget{Kind: "data_health"})
			}
			continue
		}
		managed := r.Managed && r.Contract != nil
		if managed && (r.Contract.State != ProductStateOpen || (r.Contract.Kind != ProductTermDeposit && r.Contract.Kind != ProductLockedProduct)) {
			continue
		}
		policy := s.Policy
		if policy != nil && policy.AccessKind == AccessExcluded {
			out.ScopeWarnings = append(out.ScopeWarnings, "excluded_sources_omitted")
			var anchor *string
			if r.ExplicitPolicy != nil {
				anchor = policy.UnlockOn
			}
			if managed {
				if r.Contract.MaturityOn != nil {
					anchor = r.Contract.MaturityOn
				} else if anchor == nil {
					anchor = policy.ReceiptOnOverride
				}
			}
			if anchor != nil {
				addCheck(s, "scope_note", []string{"schedule_excluded"}, anchor, target)
			}
		} else {
			item := upcomingSchedule(s, r, today, end)
			reasons := upcomingMissing(s, r, base)
			if item != nil {
				if name, ok := accountNames[item.AccountID]; ok {
					item.AccountName = &name
				}
				item.ReasonCodes = upcomingStrings(reasons)
				if item.Amount != nil && len(reasons) > 0 {
					item.AmountStatus = "partial"
				}
				if len(reasons) > 0 {
					out.Completeness = StatusPartial
				}
				actionBySource[s.SourceKey] = len(out.Items)
				out.Items = append(out.Items, *item)
			} else {
				addCheck(s, "data_issue", reasons, nil, target)
			}
		}
	}
	// Merge checks into related actions to avoid counting the same data gap twice.
	for _, c := range checks {
		if c.Category == "data_issue" {
			if i, ok := actionBySource[c.SourceKey]; ok {
				out.Items[i].ReasonCodes = upcomingStrings(append(out.Items[i].ReasonCodes, c.ReasonCodes...))
				for _, target := range c.Targets {
					out.Items[i].Targets = appendUpcomingTarget(out.Items[i].Targets, target)
				}
				continue
			}
		}
		out.DataChecks = append(out.DataChecks, c)
	}
	for i := range out.Items {
		item := &out.Items[i]
		item.Targets = appendUpcomingTarget(item.Targets, item.PrimaryTarget)
		sortUpcomingTargets(item.Targets)
		item.ReasonCodes = upcomingStrings(item.ReasonCodes)
		if item.Amount != nil && len(item.ReasonCodes) > 0 {
			item.AmountStatus = "partial"
		}
		item.Assumptions = upcomingStrings(item.Assumptions)
		if item.Group == "eligible" {
			out.Counts.Eligible++
			continue
		}
		out.Counts.Total++
		if item.Group == "attention" {
			out.Counts.Attention++
		} else {
			out.Counts.Scheduled++
		}
		if item.Phase == "receipt_due" {
			out.Counts.ReceiptDue++
		}
		for _, a := range item.Assumptions {
			if a == string(AssumptionWeekdaysNoHolidays) {
				out.ScopeWarnings = append(out.ScopeWarnings, "weekdays_no_holidays")
			}
		}
	}
	sort.Slice(out.Items, func(i, j int) bool {
		a, b := out.Items[i], out.Items[j]
		if a.Priority != b.Priority {
			return a.Priority < b.Priority
		}
		if upcomingDate(a.SortOn) != upcomingDate(b.SortOn) {
			return upcomingDate(a.SortOn) < upcomingDate(b.SortOn)
		}
		return a.ID < b.ID
	})
	sort.Slice(out.DataChecks, func(i, j int) bool {
		a, b := out.DataChecks[i], out.DataChecks[j]
		if a.Category != b.Category {
			return a.Category < b.Category
		}
		if a.SourceKey != b.SourceKey {
			return a.SourceKey < b.SourceKey
		}
		return a.ID < b.ID
	})
	for i := range out.DataChecks {
		sortUpcomingTargets(out.DataChecks[i].Targets)
	}
	for _, c := range out.DataChecks {
		if c.Category == "data_issue" {
			out.Counts.DataChecks++
		} else {
			out.Counts.ScopeNotes++
		}
	}
	out.ScopeWarnings = upcomingStrings(out.ScopeWarnings)
	return out, nil
}

func appendUpcomingTarget(targets []UpcomingTarget, target UpcomingTarget) []UpcomingTarget {
	if target.Kind == "" {
		return targets
	}
	key, _ := jsoncodec.Marshal(target)
	for _, existing := range targets {
		v, _ := jsoncodec.Marshal(existing)
		if string(v) == string(key) {
			return targets
		}
	}
	return append(targets, target)
}

func sortUpcomingTargets(targets []UpcomingTarget) {
	sort.Slice(targets, func(i, j int) bool {
		a, _ := jsoncodec.Marshal(targets[i])
		b, _ := jsoncodec.Marshal(targets[j])
		return string(a) < string(b)
	})
}

func upcomingSchedule(s LiquiditySourceResult, raw LiquiditySource, today, end string) *UpcomingAction {
	managed := raw.Managed && raw.Contract != nil
	p := s.Policy
	var maturity, unlock, override *string
	if managed {
		maturity = raw.Contract.MaturityOn
	}
	if p != nil {
		unlock = p.UnlockOn
		override = p.ReceiptOnOverride
	}
	knownAccess := p != nil && p.AccessKind != AccessUnknown && p.AccessKind != AccessExcluded
	anchor := maturity
	anchorKind := "maturity"
	if anchor == nil && knownAccess && raw.ExplicitPolicy != nil {
		anchor = unlock
		anchorKind = "eligibility"
	}
	if anchor == nil && managed && knownAccess {
		anchor = override
		anchorKind = "scheduled_receipt"
	}
	if anchor == nil {
		return nil
	}
	normal := s.NormalRoute
	timingKnown := knownAccess && normal != nil && normal.EligibleOn != nil && normal.ReceiptOn != nil
	item := UpcomingAction{ID: "ua1/source/" + s.SourceKey + "/normal", Kind: "source_access", Group: "scheduled", Priority: 4, AccountID: s.AccountID,
		ProductID: s.ProductID, SourceKey: s.SourceKey, DisplayName: s.DisplayName, AnchorKind: anchorKind, AnchorOn: anchor, MaturityOn: maturity, EligibilityOn: unlock,
		ReceiptBasis: "unknown", AmountRole: "unknown", AmountStatus: "unknown", ReasonCodes: []string{}, Assumptions: []string{}}
	ref := s.Ref
	item.SourceRef = &ref
	item.PrimaryTarget = UpcomingTarget{Kind: "source_policy", SourceRef: &ref}
	identity := s.SourceKey
	if managed {
		id := raw.Contract.ID
		kind := raw.Contract.Kind
		item.ProductID = &id
		item.ProductKind = &kind
		item.ID = "ua1/product/" + id.String() + "/normal"
		item.Kind = "product_schedule"
		identity = id.String()
		item.PrimaryTarget = UpcomingTarget{Kind: "product", ProductID: &id}
	}
	item.OccurrenceKey = upcomingHash([]string{identity, anchorKind, upcomingDate(maturity), upcomingDate(unlock), upcomingDate(override)})
	if p != nil {
		item.PolicyRevision = p.Revision
	}
	if normal != nil {
		// Ordinary overrides remain receipt details in Available Funds, not request-date estimates here.
		if managed || override == nil {
			item.EstimatedReceiptOn = normal.ReceiptOn
		}
		item.Amount = normal.NetNative
		item.AmountRole = "estimated_net_proceeds"
		if normal.NetNative != nil {
			item.AmountStatus = "known"
		}
		for _, a := range normal.Assumptions {
			item.Assumptions = append(item.Assumptions, string(a))
		}
	}
	if timingKnown && (managed || override == nil) {
		switch {
		case maturity != nil || (managed && override != nil):
			item.ReceiptBasis = "fixed_schedule"
		case unlock != nil && *unlock >= today:
			item.ReceiptBasis = "request_on_eligible_date"
		default:
			item.ReceiptBasis = "request_today"
		}
	}
	switch {
	case s.DueUnconfirmed && managed && normal != nil && normal.ReceiptOn != nil:
		item.Phase = "receipt_due"
		item.Group = "attention"
		item.Priority = 0
		item.SortOn = normal.ReceiptOn
	case managed && maturity != nil && !timingKnown:
		if *maturity > end {
			return nil
		}
		item.Phase = "blocked"
		item.SortOn = maturity
		if *maturity <= today {
			item.Group = "attention"
			item.Priority = 2
		}
	case !knownAccess:
		return nil
	case *anchor == today:
		item.Phase = "today"
		item.Priority = 3
		item.SortOn = anchor
	case maturity != nil && *maturity < today && normal != nil && normal.ReceiptOn != nil && *normal.ReceiptOn > today:
		item.Phase = "awaiting_receipt"
		item.SortOn = normal.ReceiptOn
	case managed && maturity == nil && override != nil && timingKnown && *override > today && (unlock != nil && *unlock < today || unlock == nil && *override <= end):
		item.Phase = "scheduled_receipt"
		item.SortOn = normal.ReceiptOn
	case *anchor > today && *anchor <= end:
		item.Phase = "upcoming"
		item.SortOn = anchor
	case maturity == nil && anchorKind == "eligibility" && *anchor < today && (!managed || override == nil):
		item.Phase = "eligible"
		item.Group = "eligible"
		item.Priority = 5
		item.SortOn = anchor
	default:
		return nil
	}
	if item.SortOn != nil {
		var days int
		if *item.SortOn >= today {
			days, _ = CivilDaysBetween(today, *item.SortOn)
		} else {
			days, _ = CivilDaysBetween(*item.SortOn, today)
			days = -days
		}
		item.DaysFromToday = &days
	}
	return &item
}
func upcomingMissing(s LiquiditySourceResult, raw LiquiditySource, base CurrencyCode) []string {
	reasons := []string{}
	p := s.Policy
	n := s.NormalRoute
	if p == nil {
		reasons = append(reasons, "missing_policy")
	} else if p.AccessKind == AccessUnknown {
		reasons = append(reasons, "unknown_access")
	}
	if n == nil || n.ReceiptOn == nil {
		reasons = append(reasons, "unknown_receipt_timing")
	}
	if n == nil || n.NetNative == nil {
		reasons = append(reasons, "unknown_amount")
	}
	if p != nil && p.NormalExitFee == nil {
		reasons = append(reasons, "unknown_fee")
	}

	if s.NativeCurrency != base && s.FXEvidence == nil && raw.CurrentNativeValue != nil && !raw.CurrentNativeValue.IsZero() {
		reasons = append(reasons, "missing_fx")
	}
	return upcomingStrings(reasons)
}
func upcomingDate(v *string) string {
	if v == nil {
		return ""
	}
	return *v
}
func upcomingHash(v []string) string {
	b, _ := jsoncodec.Marshal(v)
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}
func upcomingStrings(v []string) []string {
	m := map[string]bool{}
	for _, s := range v {
		m[s] = true
	}
	out := make([]string, 0, len(m))
	for s := range m {
		out = append(out, s)
	}
	sort.Strings(out)
	return out
}
