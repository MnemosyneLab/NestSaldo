package sqlite

import (
	"context"
	"database/sql"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

// Each entry summarizes every input change since a group of reports was
// verified. Consecutive groups with identical bounds share one entry. A
// verification older than the retained prefix always requires a full check.
type reportImpact struct {
	After int64                     `json:"after"`
	Days  domain.WealthReportImpact `json:"days"`
}

const reportImpactLimit = 512

func earlierReportDay(a, b string) string {
	if a == "" || (b != "" && b < a) {
		return b
	}
	return a
}

func validReportImpacts(saved reportAnchor) bool {
	if len(saved.Changes) > reportImpactLimit {
		return false
	}
	after := int64(-1)
	for _, change := range saved.Changes {
		d := change.Days
		if change.After <= after || change.After >= saved.Source.Revision || d == (domain.WealthReportImpact{}) {
			return false
		}
		after = change.After
		for _, day := range []string{d.Activity, d.Valuation, d.Price, d.FX} {
			if day != "" {
				if _, err := time.Parse(time.DateOnly, day); err != nil {
					return false
				}
			}
		}
	}
	return true
}

func appendReportImpact(changes []reportImpact, next reportImpact) []reportImpact {
	out := make([]reportImpact, 0, len(changes)+1)
	for _, change := range changes {
		d := &change.Days
		d.Activity = earlierReportDay(d.Activity, next.Days.Activity)
		d.Valuation = earlierReportDay(d.Valuation, next.Days.Valuation)
		d.Price = earlierReportDay(d.Price, next.Days.Price)
		d.FX = earlierReportDay(d.FX, next.Days.FX)
		if len(out) == 0 || out[len(out)-1].Days != change.Days {
			out = append(out, change)
		}
	}
	if len(out) == 0 || out[len(out)-1].Days != next.Days {
		out = append(out, next)
	}
	if len(out) > reportImpactLimit {
		out = append([]reportImpact(nil), out[len(out)-reportImpactLimit:]...)
	}
	return out
}

func (state reportAnchor) impactSince(source domain.WealthReportSource) domain.WealthReportImpact {
	if source.HouseholdID == state.Source.HouseholdID && source.Epoch == state.Source.Epoch &&
		source.Revision >= 0 && source.Revision < state.Source.Revision {
		for i := len(state.Changes) - 1; i >= 0; i-- {
			if state.Changes[i].After <= source.Revision {
				return state.Changes[i].Days
			}
		}
	}
	return domain.WealthReportImpact{}
}

type reportChangeScope struct {
	Kind          string `json:"kind"`
	ActivityID    string `json:"activity_id"`
	EffectiveAt   string `json:"effective_at"`
	LocalDate     string `json:"effective_local_date"`
	Projection    string `json:"projection_kind"`
	Source        string `json:"source_kind"`
	QuotedAt      string `json:"quoted_at"`
	ValueAt       string `json:"value_effective_at"`
	EffectiveDate string `json:"effective_date"`
}

type reportJournal struct {
	location                 *time.Location
	days                     domain.WealthReportImpact
	activityIDs              map[string]string
	earliestProjection       string
	generations, corrections int64
	datedInput               bool
}

func (j *reportJournal) day(instant string) string {
	t, err := time.Parse(time.RFC3339Nano, instant)
	if err != nil {
		return ""
	}
	return t.In(j.location).Format(time.DateOnly)
}

// Only immutable activity inserts, their projections, and simple manual
// quotes have a forward-only dependency. A later provider close can change an
// earlier inferred market closure. Directory and configuration edits can also
// affect the entire history. Unknown or incomplete evidence always falls back.
func (j *reportJournal) observe(table, op, id, at string, raw []byte) bool {
	var s reportChangeScope
	if jsoncodec.Unmarshal(raw, &s) != nil {
		return false
	}
	day := j.day(at)
	switch table {
	case "activities":
		if op != "insert" || day == "" || s.LocalDate != day || s.EffectiveAt != at {
			return false
		}
		j.activityIDs[id] = day
		j.datedInput = true
		if s.Kind == domain.ActivityValueUpdate.String() {
			j.days.Valuation = earlierReportDay(j.days.Valuation, day)
		} else {
			j.days.Activity = earlierReportDay(j.days.Activity, day)
		}
	case "activity_effects", "activity_trade_details", "activity_dividend_details":
		return op == "insert" && day != "" && j.activityIDs[s.ActivityID] == day
	case "activity_correction_groups":
		if op != "insert" {
			return false
		}
		j.corrections++
	case "account_values", "account_cash_values", "holding_quantity_values":
		// Replay may rewrite later event projections or projections starting at
		// a corrected original's earlier date. Record the earliest projection
		// day and validate it once correctionStart resolves any root dates.
		if day == "" || s.EffectiveAt != at || (s.Projection != "event" && s.Projection != "replay") || len(j.activityIDs) == 0 {
			return false
		}
		j.earliestProjection = earlierReportDay(j.earliestProjection, day)
	case "instrument_quotes", "fx_quotes":
		if s.Source != "manual" || day == "" || s.QuotedAt != at || s.ValueAt != "" || s.EffectiveDate != "" {
			return false
		}
		j.datedInput = true
		if table == "fx_quotes" {
			j.days.FX = earlierReportDay(j.days.FX, day)
		} else {
			j.days.Price = earlierReportDay(j.days.Price, day)
		}
	default:
		return false
	}
	return true
}

// Read only the contiguous tail after the previous checkpoint's physical
// revision. Known metadata writes were already verified in their own
// transactions. No app_configuration write in this tail can be skipped.
func readReportImpact(ctx context.Context, tx *sql.Tx, saved, state reportAnchor) (reportImpact, error) {
	if saved.Resolver == "" || saved.Resolver != state.Resolver || state.Physical-saved.Physical > financialJournalMaxRetained {
		return reportImpact{}, nil
	}
	id := state.Source.HouseholdID.String()
	var zone string
	var floor int64
	err := tx.QueryRowContext(ctx, `SELECT o.timezone,r.journal_floor FROM history_origins o
		JOIN financial_source_revision r USING(household_id) WHERE o.household_id=?`, id).Scan(&zone, &floor)
	if err == sql.ErrNoRows || (err == nil && (zone == "" || saved.Physical < floor)) {
		return reportImpact{}, nil
	}
	if err != nil {
		return reportImpact{}, err
	}
	loc, err := time.LoadLocation(zone)
	if err != nil {
		return reportImpact{}, nil
	}
	rows, err := tx.QueryContext(ctx, `SELECT revision,source_table,operation,source_id,
		old_effective_at,new_effective_at,old_scope_json,new_scope_json
		FROM financial_source_changes WHERE household_id=? AND revision>? AND revision<=?
		ORDER BY revision,change_ordinal`, id, saved.Physical, state.Physical)
	if err != nil {
		return reportImpact{}, err
	}
	defer rows.Close()
	j := reportJournal{location: loc, activityIDs: make(map[string]string)}
	revision := saved.Physical
	for rows.Next() {
		var n int64
		var table, op, key string
		var oldAt, newAt sql.NullString
		var oldScope, newScope []byte
		if err := rows.Scan(&n, &table, &op, &key, &oldAt, &newAt, &oldScope, &newScope); err != nil {
			return reportImpact{}, err
		}
		revision++
		if n != revision {
			return reportImpact{}, nil
		}
		if table == "history_snapshot_state" {
			// Only accept a generation advance paired with a dated input.
			if op != "update" || !j.datedInput {
				return reportImpact{}, nil
			}
			j.generations++
			j.datedInput = false
			continue
		}
		if op != "insert" && !j.observe(table, op, key, oldAt.String, oldScope) ||
			op != "delete" && !j.observe(table, op, key, newAt.String, newScope) {
			return reportImpact{}, nil
		}
	}
	if err := rows.Err(); err != nil {
		return reportImpact{}, err
	}
	if revision != state.Physical || j.generations != state.Generation-saved.Generation {
		return reportImpact{}, nil
	}
	if j.corrections > 0 {
		first, err := j.correctionStart(ctx, tx, id, saved.Physical, state.Physical)
		if err != nil || first == "" {
			return reportImpact{}, err
		}
		j.days.Activity = earlierReportDay(j.days.Activity, first)
	}
	if j.earliestProjection != "" {
		earliestInput := earlierReportDay(j.days.Activity, j.days.Valuation)
		if earliestInput == "" || j.earliestProjection < earliestInput {
			return reportImpact{}, nil
		}
	}
	return reportImpact{After: saved.Source.Revision, Days: j.days}, nil
}

// Corrections of corrections inherit the root's economic date, even
// when a legacy replacement has a later recorded timestamp.
func (j *reportJournal) correctionStart(ctx context.Context, tx *sql.Tx, id string, after, through int64) (string, error) {
	rows, err := tx.QueryContext(ctx, `WITH RECURSIVE chain(group_id,activity_id) AS (
		SELECT g.id,g.original_activity_id FROM financial_source_changes c
		JOIN activity_correction_groups g ON g.id=c.source_id
		WHERE c.household_id=? AND c.revision>? AND c.revision<=? AND c.source_table='activity_correction_groups'
		UNION
		SELECT c.group_id,g.original_activity_id FROM chain c
		JOIN activity_correction_groups g ON g.replacement_activity_id=c.activity_id
		) SELECT a.effective_at,a.effective_local_date FROM chain c JOIN activities a ON a.id=c.activity_id
	WHERE NOT EXISTS(SELECT 1 FROM activity_correction_groups g WHERE g.replacement_activity_id=a.id)`, id, after, through)
	if err != nil {
		return "", err
	}
	defer rows.Close()
	var count int64
	var first string
	for rows.Next() {
		var at, date string
		if err := rows.Scan(&at, &date); err != nil {
			return "", err
		}
		if date == "" || date != j.day(at) {
			return "", nil
		}
		first = earlierReportDay(first, date)
		count++
	}
	if count != j.corrections {
		return "", rows.Err()
	}
	return first, rows.Err()
}
