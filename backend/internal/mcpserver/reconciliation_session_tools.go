package mcpserver

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/google/jsonschema-go/jsonschema"
)

type ReconciliationReadInput struct {
	SessionID string `json:"sessionId,omitempty"`
	Section   string `json:"section,omitempty" jsonschema:"accounts, items, changes, links, or attempts; attempts requires accountId and itemId"`
	AccountID string `json:"accountId,omitempty"`
	ItemID    string `json:"itemId,omitempty"`
	Status    string `json:"status,omitempty"`
	From      string `json:"from,omitempty" jsonschema:"Inclusive started civil date in the ledger timezone"`
	To        string `json:"to,omitempty" jsonschema:"Inclusive started civil date in the ledger timezone"`
	Sort      string `json:"sort,omitempty" jsonschema:"asc or desc; default desc for sessions, asc for detail"`
	Cursor    string `json:"cursor,omitempty"`
	Limit     int    `json:"limit,omitempty" jsonschema:"Default 25; maximum 100"`
}
type ReconciliationSessionListInput struct {
	AccountID string `json:"accountId,omitempty"`
	Status    string `json:"status,omitempty" jsonschema:"Optional session status: in_progress, paused or completed"`
	From      string `json:"from,omitempty" jsonschema:"Inclusive started civil date (YYYY-MM-DD) in the ledger timezone"`
	To        string `json:"to,omitempty" jsonschema:"Inclusive started civil date (YYYY-MM-DD) in the ledger timezone"`
	Sort      string `json:"sort,omitempty" jsonschema:"asc or desc (default desc)"`
	Cursor    string `json:"cursor,omitempty"`
	Limit     int    `json:"limit,omitempty" jsonschema:"Default 25; maximum 100"`
}
type ReconciliationSessionPageInput struct {
	SessionID string `json:"sessionId" jsonschema:"Committed reconciliation session UUID"`
	Section   string `json:"section" jsonschema:"accounts, items, changes, links or attempts; attempts requires accountId and itemId"`
	AccountID string `json:"accountId,omitempty"`
	ItemID    string `json:"itemId,omitempty"`
	Status    string `json:"status,omitempty" jsonschema:"Optional item outcome filter (pending, confirmed, skipped, unresolved)"`
	Sort      string `json:"sort,omitempty" jsonschema:"asc or desc (default asc)"`
	Cursor    string `json:"cursor,omitempty"`
	Limit     int    `json:"limit,omitempty" jsonschema:"Default 25; maximum 100"`
}
type ReconciliationItemInput struct {
	SessionID string `json:"sessionId" jsonschema:"Committed reconciliation session UUID"`
	AccountID string `json:"accountId" jsonschema:"Account UUID in this session"`
	ItemID    string `json:"itemId" jsonschema:"Check item ID (e.g. balance, cash:USD, scope or holding/product item ID)"`
}
type ReconciliationSessionInput struct {
	ID        string `json:"id" jsonschema:"Committed reconciliation session UUID"`
	AccountID string `json:"accountId,omitempty" jsonschema:"Filter initial items by account; header counts remain session-wide"`
	Limit     int    `json:"limit,omitempty" jsonschema:"Initial item rows, default 25, maximum 100"`
}

type reconciliationSessionRead struct {
	domain.ReconciliationSession
	ItemPage any `json:"itemPage"`
}

type reconciliationPage struct {
	Items      []any  `json:"items"`
	Total      int    `json:"total"`
	NextCursor string `json:"nextCursor,omitempty"`
	Revision   int64  `json:"revision,omitempty"`
}
type reconciliationCursor struct {
	Hash   string `json:"hash"`
	Offset int    `json:"offset"`
}

func pageReconciliation(in ReconciliationReadInput, items []any, revision int64, contexts ...context.Context) (any, error) {
	ctx := context.Background()
	if len(contexts) > 0 {
		ctx = contexts[0]
	}
	limit := in.Limit
	if limit == 0 {
		limit = 25
	}
	if limit < 1 || limit > 100 {
		return nil, fail("validation", "limit must be 1 to 100")
	}
	query := in
	query.Cursor = ""
	query.Limit = 0
	raw, _ := jsoncodec.Marshal(struct {
		Query    ReconciliationReadInput
		Items    []any
		Revision int64
	}{query, items, revision})
	digest := sha256.Sum256(raw)
	hash := hex.EncodeToString(digest[:])
	offset := 0
	if len(in.Cursor) > 1024 {
		return nil, fail("validation", "invalid reconciliation cursor")
	}
	if in.Cursor != "" {
		raw, err := base64.RawURLEncoding.DecodeString(in.Cursor)
		if err != nil || len(raw) > 512 {
			return nil, fail("validation", "invalid reconciliation cursor")
		}
		var c reconciliationCursor
		if jsoncodec.Unmarshal(raw, &c) != nil || c.Hash != hash {
			return nil, fail("stale_cursor", "reconciliation changed; restart paging")
		}
		offset = c.Offset
	}
	if offset < 0 || offset > len(items) {
		return nil, fail("validation", "invalid reconciliation cursor offset")
	}
	end := offset + limit
	if end > len(items) {
		end = len(items)
	}
	// Count both SDK representations and transport overhead, not just the DTO.
	// Shrink before dispatch; each emitted cursor advances past exactly the rows
	// delivered. This applies to reads only, never executed mutation receipts.
	var result reconciliationPage
	for {
		result = reconciliationPage{Items: items[offset:end], Total: len(items), Revision: revision}
		if end < len(items) {
			raw, err := jsoncodec.Marshal(reconciliationCursor{Hash: hash, Offset: end})
			if err != nil {
				return nil, err
			}
			result.NextCursor = base64.RawURLEncoding.EncodeToString(raw)
		}
		fits, err := readFitsProjected(ctx, result)
		if err != nil {
			return nil, err
		}
		if fits {
			break
		}
		if end-offset <= 1 {
			return nil, fail("too_large", "single reconciliation item exceeds the MCP wire budget; use a narrower evidence workflow")
		}
		end--
	}

	return result, nil
}
func (s *Service) reconciliationSessionTools(server *toolSet, mode string) {
	readTool(server, "list_reconciliation_sessions", "Bounded reconciliation history and in-progress sessions. Filter status, accountId and started civil date from/to; sort asc/desc. Default 25, max 100, stable content-bound cursor with stale_cursor on change.", func(ctx context.Context, in ReconciliationSessionListInput) (any, error) {
		return s.listReconciliationSessions(ctx, ReconciliationReadInput{
			AccountID: in.AccountID, Status: in.Status, From: in.From, To: in.To,
			Sort: in.Sort, Cursor: in.Cursor, Limit: in.Limit,
		})
	}, reconciliationSessionListSchema())
	readTool(server, "get_reconciliation_session", "Read a reconciliation header, session-wide outcome counts and the first compact item page. Follow itemPage.page.nextCursor with get_read_page. Use get_reconciliation_session_page for accounts, changes, links and attempts, or get_reconciliation_item for full reviewed facts. Completed records remain immutable and recheck status is separate.", func(ctx context.Context, in ReconciliationSessionInput) (any, error) {
		session, err := s.app.GetReconciliationSession(ctx, in.ID)
		if err != nil {
			return nil, err
		}
		query := ReconciliationReadInput{SessionID: in.ID, AccountID: in.AccountID, Section: "items", Limit: in.Limit}
		rows := reconciliationItemRows(session, query)
		session.Accounts = nil
		project := func(page any) (any, error) {
			items, err := server.projectPage("get_reconciliation_session_page", query, page)
			if err != nil {
				return nil, err
			}
			return reconciliationSessionRead{ReconciliationSession: session, ItemPage: items}, nil
		}
		page, err := pageReconciliation(query, rows, session.Revision, context.WithValue(ctx, pageProjectKey{}, pageProjection(project)))
		if err != nil {
			return nil, err
		}
		return project(page)
	})
	readTool(server, "get_reconciliation_session_page", "Page a reconciliation session's accounts, items, changes, links or attempts. changes are those since the prior successful check, including backdated entries, with recorded and effective times. Needs sessionId and section; filter by accountId and item status; attempts also needs accountId and itemId. Item rows omit full detail: get_reconciliation_item returns single-point evidence. Links keep the exact reviewed-before and committed-after evidence. Cursors are bound to the session revision; stale_cursor means restart that traversal.", func(ctx context.Context, in ReconciliationSessionPageInput) (any, error) {
		return s.reconciliationSessionPage(ctx, ReconciliationReadInput{
			SessionID: in.SessionID, Section: in.Section, AccountID: in.AccountID,
			ItemID: in.ItemID, Status: in.Status, Sort: in.Sort, Cursor: in.Cursor, Limit: in.Limit,
		})
	}, reconciliationSessionPageSchema())
	readTool(server, "get_reconciliation_item", "Read one complete saved/working check point including product terms, exact values, source precision and reviewed financial revision. Liability values and references use debt basis: negative card debt is an overpayment. Attempts are separate pageable evidence with attemptCount, never silently truncated.", func(ctx context.Context, in ReconciliationItemInput) (any, error) {
		v, e := s.app.GetReconciliationSession(ctx, in.SessionID)
		if e != nil {
			return nil, e
		}
		for _, a := range v.Accounts {
			if a.AccountID != in.AccountID {
				continue
			}
			for _, item := range a.Items {
				if item.ID == in.ItemID {
					count := len(item.Attempts)
					item.Attempts = nil
					return map[string]any{"item": item, "attemptCount": count, "sessionRevision": v.Revision}, nil
				}
			}
		}
		return nil, fail("not_found", "reconciliation item not found")
	})
	if mode != ReadWrite {
		return
	}
	readTool(server, "preview_reconciliation_session", "Preview a reconciliation session action: start, pause, resume, check or finish. start selects active accountIds (omitted means all, max 100); the others need sessionId and expectedRevision. check needs accountId, itemId, the current financialRevision and an outcome (confirmed, skipped, unresolved or pending). confirmed needs source.asOfDate on or before the ledger date (optional HH:mm in the ledger timezone; reference optional); skipped and unresolved need a note; a partial finish needs allowPartial and an explanation. Never fabricate an attestation; a correction never confirms items. For multiple reviewed points use preview_reconciliation_attestations. Inspect the preview, then commit_plan.", func(ctx context.Context, in application.ReconciliationAction) (any, error) {
		// The desktop shows every proposed item. The MCP session envelope is
		// deliberately bounded and has no pageable preview-item protocol yet.
		if in.Action == "check_account" {
			return nil, fail("validation", "account-wide confirmation requires the desktop account review; use explicit item IDs with preview_reconciliation_attestations")
		}
		if in.Action == "check_today" || in.Action == "attest_batch" {
			return nil, fail("validation", "use action check or preview_reconciliation_attestations")
		}
		p, e := s.app.PreviewReconciliationSession(ctx, in)
		if e != nil {
			return nil, e
		}
		if e = s.saveReconciliationSessionPlan(p); e != nil {
			return nil, e
		}
		var checked *domain.ReconciliationItem
		if in.Action == "check" {
			for _, a := range p.Result.Accounts {
				if a.AccountID == in.AccountID {
					for _, item := range a.Items {
						if item.ID == in.ItemID {
							copy := item
							copy.Attempts = nil
							checked = &copy
						}
					}
				}
			}
		}
		result := p.Result
		for i := range result.Accounts {
			result.Accounts[i].Items = nil
		}
		return map[string]any{"planId": p.ID, "expiresAt": p.ExpiresAt, "result": result, "action": p.Action, "checkedItem": checked}, nil
	}, reconciliationActionSchema())
	readTool(server, "preview_reconciliation_attestations",
		"Preview 1–20 explicitly reviewed confirmations with a shared session revision and civil asOfDate on or before the ledger date, plus each accountId, itemId and current financialRevision. List scope only if reviewed separately. Optional referenceValue is compared exactly for current-day balance, cash or quantity. Any item error prevents a plan. With user approval commit_plan once, then verify its compact attestations. Writes check evidence only. Use preview_reconciliation for financial adjustments.",
		s.previewReconciliationAttestations, reconciliationAttestationsSchema())
}
func (s *Service) saveReconciliationSessionPlan(plan application.ReconciliationSessionPlan) error {
	return s.writePrivate(filepath.Join(s.dir, "plans", plan.ID+".json"), struct {
		ID   string                                `json:"id"`
		Type string                                `json:"type"`
		Plan application.ReconciliationSessionPlan `json:"plan"`
	}{plan.ID, "reconciliation_session", plan})
}

type reconciliationAttestationRow struct {
	domain.ReconciliationAttestation
	Error *apierror.WireError `json:"error,omitempty"`
}

func (s *Service) previewReconciliationAttestations(ctx context.Context, in application.ReconciliationAttestationBatch) (any, error) {
	p, err := s.app.PreviewReconciliationAttestations(ctx, in)
	if err != nil {
		var problems *application.ReconciliationAttestationProblem
		if !errors.As(err, &problems) {
			return nil, err
		}
		rows := make([]reconciliationAttestationRow, 0, len(problems.Items))
		for _, item := range problems.Items {
			row := reconciliationAttestationRow{ReconciliationAttestation: item.ReconciliationAttestation}
			if item.Error != nil {
				row.Error = safeError(item.Error)
			}
			rows = append(rows, row)
		}
		return map[string]any{"sessionId": in.SessionID, "ready": false, "items": rows}, nil
	}
	if err := s.saveReconciliationSessionPlan(p); err != nil {
		return nil, err
	}
	return map[string]any{
		"ready": true, "planId": p.ID, "expiresAt": p.ExpiresAt, "sessionId": p.Result.ID,
		"proposedRevision": p.Result.Revision, "counts": p.Result.Counts, "items": p.Result.Attestations,
	}, nil
}

func reconciliationAttestationsSchema() *jsonschema.Schema {
	schema, err := jsonschema.For[application.ReconciliationAttestationBatch](nil)
	if err != nil {
		panic(err)
	}
	minItems, maxItems := 1, application.MaxReconciliationAttestations
	items := schema.Properties["items"]
	items.MinItems, items.MaxItems = &minItems, &maxItems
	uuidLength, itemIDLength, dateLength, referenceLength := 36, 128, 10, 36
	schema.Properties["sessionId"].MinLength, schema.Properties["sessionId"].MaxLength = &uuidLength, &uuidLength
	schema.Properties["asOfDate"].MinLength, schema.Properties["asOfDate"].MaxLength = &dateLength, &dateLength
	items.Items.Properties["accountId"].MinLength, items.Items.Properties["accountId"].MaxLength = &uuidLength, &uuidLength
	items.Items.Properties["itemId"].MinLength, items.Items.Properties["itemId"].MaxLength = &minItems, &itemIDLength
	items.Items.Properties["referenceValue"].MaxLength = &referenceLength
	firstRevision, zero := 1.0, 0.0
	schema.Properties["expectedRevision"].Minimum = &firstRevision
	items.Items.Properties["financialRevision"].Minimum = &zero
	return schema
}

func (s *Service) listReconciliationSessions(ctx context.Context, in ReconciliationReadInput) (any, error) {
	for _, date := range []string{in.From, in.To} {
		if date != "" {
			if _, err := time.Parse("2006-01-02", date); err != nil {
				return nil, fail("validation", "date filters must be YYYY-MM-DD")
			}
		}
	}
	if in.From != "" && in.To != "" && in.From > in.To {
		return nil, fail("validation", "date filters must be ordered")
	}
	if in.Sort != "" && in.Sort != "asc" && in.Sort != "desc" {
		return nil, fail("validation", "sort must be asc or desc")
	}
	if in.Status != "" && in.Status != "in_progress" && in.Status != "paused" && in.Status != "completed" {
		return nil, fail("validation", "invalid session status")
	}
	values, e := s.app.ListReconciliationSessions(ctx)
	if e != nil {
		return nil, e
	}
	origin, e := s.app.HistoryOrigin(ctx)
	if e != nil {
		return nil, e
	}
	location := time.UTC
	if origin != nil {
		if loaded, err := time.LoadLocation(origin.Timezone); err == nil {
			location = loaded
		}
	}
	rows := []any{}
	for _, v := range values {
		started, err := time.Parse(time.RFC3339Nano, v.StartedAt)
		if err != nil {
			return nil, &domain.Error{Code: domain.ErrIntegrity, Field: "startedAt", Message: "invalid reconciliation start timestamp"}
		}
		date := started.In(location).Format(time.DateOnly)
		if in.Status != "" && v.Status != in.Status || in.From != "" && date < in.From || in.To != "" && date > in.To {
			continue
		}
		if in.AccountID != "" {
			full, e := s.app.GetReconciliationSession(ctx, v.ID)
			if e != nil {
				return nil, e
			}
			found := false
			for _, a := range full.Accounts {
				if a.AccountID == in.AccountID {
					found = true
				}
			}
			if !found {
				continue
			}
		}
		rows = append(rows, v)
	}
	if in.Sort == "asc" {
		for i, j := 0, len(rows)-1; i < j; i, j = i+1, j-1 {
			rows[i], rows[j] = rows[j], rows[i]
		}
	}
	return pageReconciliation(in, rows, 0, ctx)
}
func (s *Service) reconciliationSessionPage(ctx context.Context, in ReconciliationReadInput) (any, error) {
	if in.Sort != "" && in.Sort != "asc" && in.Sort != "desc" {
		return nil, fail("validation", "sort must be asc or desc")
	}
	v, e := s.app.GetReconciliationSession(ctx, in.SessionID)
	if e != nil {
		return nil, e
	}
	rows := []any{}
	switch in.Section {
	case "accounts":
		for _, a := range v.Accounts {
			if in.AccountID != "" && a.AccountID != in.AccountID {
				continue
			}
			a.Items = nil
			rows = append(rows, a)
		}
	case "items":
		rows = reconciliationItemRows(v, in)
	case "attempts":
		if in.AccountID == "" || in.ItemID == "" {
			return nil, fail("validation", "attempts requires accountId and itemId")
		}
		for _, a := range v.Accounts {
			if a.AccountID != in.AccountID {
				continue
			}
			for _, item := range a.Items {
				if item.ID != in.ItemID || in.Status != "" && item.Outcome != in.Status {
					continue
				}
				for _, attempt := range item.Attempts {
					rows = append(rows, attempt)
				}
			}
		}
	case "changes":
		changes, e := s.app.ReconciliationChanges(ctx, in.SessionID, in.AccountID)
		if e != nil {
			return nil, e
		}
		for _, change := range changes {
			rows = append(rows, change)
		}
	case "links":
		links, e := s.app.ReconciliationLinkedChanges(ctx, in.SessionID)
		if e != nil {
			return nil, e
		}
		for _, link := range links {
			if in.AccountID != "" && link.AccountID != in.AccountID || in.ItemID != "" && link.ItemID != in.ItemID {
				continue
			}
			rows = append(rows, link)
		}
	default:
		return nil, fail("validation", "section must be accounts, items, attempts, changes or links")
	}
	// Repository and account/item identifiers define a deterministic order.
	if in.Section == "accounts" {
		sort.SliceStable(rows, func(i, j int) bool {
			return strings.Compare(rows[i].(domain.ReconciliationAccount).AccountID, rows[j].(domain.ReconciliationAccount).AccountID) < 0
		})
	}
	if in.Sort == "desc" {
		for i, j := 0, len(rows)-1; i < j; i, j = i+1, j-1 {
			rows[i], rows[j] = rows[j], rows[i]
		}
	}
	return pageReconciliation(in, rows, v.Revision, ctx)
}

func reconciliationItemRows(session domain.ReconciliationSession, in ReconciliationReadInput) []any {
	rows := []any{}
	for _, account := range session.Accounts {
		if in.AccountID != "" && account.AccountID != in.AccountID {
			continue
		}
		for _, item := range account.Items {
			if in.ItemID != "" && item.ID != in.ItemID || in.Status != "" && item.Outcome != in.Status {
				continue
			}
			count := len(item.Attempts)
			item.Attempts = nil
			item.Detail = nil
			rows = append(rows, map[string]any{"item": item, "attemptCount": count})
		}
	}
	return rows
}

func reconciliationSessionListSchema() *jsonschema.Schema {
	schema, err := jsonschema.For[ReconciliationSessionListInput](nil)
	if err != nil {
		panic(err)
	}
	setSchemaEnum(schema.Properties["status"], []string{"in_progress", "paused", "completed"})
	setSchemaEnum(schema.Properties["sort"], []string{"asc", "desc"})
	return schema
}

func reconciliationSessionPageSchema() *jsonschema.Schema {
	schema, err := jsonschema.For[ReconciliationSessionPageInput](nil)
	if err != nil {
		panic(err)
	}
	setSchemaEnum(schema.Properties["section"], []string{"accounts", "items", "changes", "links", "attempts"})
	setSchemaEnum(schema.Properties["status"], []string{"pending", "confirmed", "skipped", "unresolved"})
	setSchemaEnum(schema.Properties["sort"], []string{"asc", "desc"})
	schema.If = &jsonschema.Schema{
		Properties: map[string]*jsonschema.Schema{"section": {Enum: []any{"attempts"}}},
		Required:   []string{"section"},
	}
	schema.Then = &jsonschema.Schema{Required: []string{"accountId", "itemId"}}
	return schema
}

// Keep persisted source JSON stable for existing plans and receipts. Only the
// request schema relaxes reference presence; omitted text decodes to empty.
func reconciliationActionSchema() *jsonschema.Schema {
	schema, err := jsonschema.For[application.ReconciliationAction](nil)
	if err != nil {
		panic(err)
	}
	delete(schema.Properties, "scopeReviewed")
	setSchemaEnum(schema.Properties["action"], []string{"start", "pause", "resume", "check", "finish"})
	setSchemaEnum(schema.Properties["outcome"], []string{"confirmed", "skipped", "unresolved", "pending"})
	source := schema.Properties["source"]
	source.Required = slices.DeleteFunc(source.Required, func(field string) bool { return field == "reference" })
	source.Properties["reference"].Description = "Optional statement or source reference; leave absent when unknown"
	schema.OneOf = []*jsonschema.Schema{
		{Properties: map[string]*jsonschema.Schema{"action": {Enum: []any{"start"}}}, Required: []string{"action"}},
		{Properties: map[string]*jsonschema.Schema{"action": {Enum: []any{"pause"}}}, Required: []string{"action", "sessionId", "expectedRevision"}},
		{Properties: map[string]*jsonschema.Schema{"action": {Enum: []any{"resume"}}}, Required: []string{"action", "sessionId", "expectedRevision"}},
		{Properties: map[string]*jsonschema.Schema{"action": {Enum: []any{"finish"}}}, Required: []string{"action", "sessionId", "expectedRevision"}},
		{Properties: map[string]*jsonschema.Schema{"action": {Enum: []any{"check"}}}, Required: []string{"action", "sessionId", "expectedRevision", "accountId", "itemId", "financialRevision", "outcome"}},
	}
	return schema
}
