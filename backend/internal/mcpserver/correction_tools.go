package mcpserver

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"path/filepath"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/google/uuid"
)

type CorrectionInput struct {
	Action      string                        `json:"action" jsonschema:"fix replaces an original historical activity and replays later records; undo posts an inverse at preview time"`
	ActivityID  string                        `json:"activityId"`
	Replacement *history.ChangeCommandRequest `json:"replacement,omitempty" jsonschema:"Required for fix. Supply a complete command without timestamps or mutationId. A card purchase uses money_added with reason card_purchase and a positive amount. Trades require an existing holdingId. position_import is unsupported."`
}

type correctionPlan struct {
	Type        string          `json:"type"`
	ID          string          `json:"id"`
	Input       CorrectionInput `json:"input"`
	EffectiveAt time.Time       `json:"effectiveAt"`
	Version     string          `json:"version"`
	ExpiresAt   time.Time       `json:"expiresAt"`
}

type CorrectionPlanPreview struct {
	PlanID      string                        `json:"planId"`
	ExpiresAt   string                        `json:"expiresAt"`
	Action      string                        `json:"action"`
	ActivityID  string                        `json:"activityId"`
	Replacement *history.ChangeCommandRequest `json:"replacement,omitempty"`
	Preview     wire.ChangePreviewDTO         `json:"preview"`
}

func (s *Service) correctionTools(server *toolSet) {
	readTool(server, "preview_correction", "Read get_activity first. fix replaces activityId at its original effective time and replays later records. To fix an eligible old credit-card purchase, use replacement={kind:money_added, reason:card_purchase, accountId, amount, currency} with a positive amount. It increases debt owed and records spending. Omit timestamps. reason=reconciliation alone does not block a fix. If reconciliation_linked_activity, stop and report without a substitute write. undo reverses at preview time and takes no replacement. Already corrected or reversed records, managed products and invalid replay are rejected. Inspect the preview, commit_plan, then read current balances.", s.previewCorrection)
}

func (s *Service) previewCorrection(ctx context.Context, in CorrectionInput) (any, error) {
	id, err := domain.ParseActivityID(in.ActivityID)
	if err != nil {
		return nil, err
	}
	if in.Action != "fix" && in.Action != "undo" {
		return nil, fail("validation", "action must be fix or undo")
	}
	if in.Action == "undo" && in.Replacement != nil {
		return nil, fail("validation", "undo does not accept a replacement")
	}
	var preview domain.ChangePreview
	var version string
	if in.Action == "fix" {
		if in.Replacement == nil {
			return nil, fail("validation", "fix requires a replacement")
		}
		request := *in.Replacement
		if request.EffectiveAt != "" || request.EffectiveLocalDate != "" || request.EffectiveLocalTime != "" {
			return nil, fail("validation", "fix preserves the original effective time; omit replacement timestamps")
		}
		if request.ReconciliationLink != nil {
			return nil, fail("validation", "a historical replacement cannot carry reconciliationLink; use linked ledger recording or current target correction")
		}
		if request.Kind == "position_import" {
			return nil, fail("validation", "position_import is not a correction replacement")
		}
		if err := validateChangeRequest(request); err != nil {
			return nil, err
		}
		preview, version, err = s.app.PreviewFixChangeGuardedWith(ctx, id, func(ctx context.Context) (any, error) {
			original, err := s.app.Activity(ctx, id)
			if err != nil {
				return nil, err
			}
			request.EffectiveAt = original.EffectiveAt.Format(time.RFC3339Nano)
			origin, err := s.app.HistoryOrigin(ctx)
			if err != nil {
				return nil, err
			}
			if origin == nil {
				return nil, fail("history_origin_missing", "ledger history origin is missing")
			}
			return ledgerCommand(request, origin)
		})
		in.Replacement = &request
	} else {
		preview, version, err = s.app.PreviewUndoChangeGuarded(ctx, id)
	}
	if err != nil {
		return nil, err
	}
	plan := correctionPlan{Type: "correction", ID: uuid.NewString(), Input: in, EffectiveAt: preview.Activity.EffectiveAt, Version: version, ExpiresAt: time.Now().UTC().Add(planLifetime)}
	if err := s.writePrivate(filepath.Join(s.dir, "plans", plan.ID+".json"), plan); err != nil {
		return nil, err
	}
	return CorrectionPlanPreview{PlanID: plan.ID, ExpiresAt: plan.ExpiresAt.Format(time.RFC3339Nano), Action: in.Action, ActivityID: in.ActivityID, Replacement: in.Replacement, Preview: wire.FromChangePreview(preview)}, nil
}

func (s *Service) commitCorrection(ctx context.Context, in CommitChangeInput) (any, error) {
	raw, err := s.loadPreviewPlan(in.PlanID, "correction")
	if err != nil {
		return nil, err
	}
	var plan correctionPlan
	if err := jsoncodec.Unmarshal(raw, &plan); err != nil {
		return nil, err
	}
	id, err := domain.ParseActivityID(plan.Input.ActivityID)
	if err != nil {
		return nil, err
	}
	payload, err := jsoncodec.Marshal(struct {
		Input       CorrectionInput
		EffectiveAt time.Time
	}{plan.Input, plan.EffectiveAt})
	if err != nil {
		return nil, err
	}
	digest := sha256.Sum256(append([]byte("ledger_correction\n"), payload...))
	hash := hex.EncodeToString(digest[:])
	var preview domain.ChangePreview
	err = s.app.WithWrite(ctx, func(ctx context.Context) error {
		version := plan.Version
		if !time.Now().Before(plan.ExpiresAt) {
			version = "expired"
		}
		var err error
		switch plan.Input.Action {
		case "undo":
			preview, err = s.app.RecordUndoChangeGuardedAt(ctx, id, plan.EffectiveAt, plan.ID, hash, version)
		case "fix":
			if plan.Input.Replacement == nil {
				return fail("validation", "stored correction has no replacement")
			}
			origin, originErr := s.app.HistoryOrigin(ctx)
			if originErr != nil {
				return originErr
			}
			if origin == nil {
				return fail("history_origin_missing", "ledger history origin is missing")
			}
			command, commandErr := ledgerCommand(*plan.Input.Replacement, origin)
			if commandErr != nil {
				return commandErr
			}
			preview, err = s.app.RecordFixChangeGuarded(ctx, id, command, plan.ID, hash, version)
		default:
			return fail("validation", "invalid stored correction action")
		}
		return err
	})
	if err != nil {
		// Snapshot refresh follows the atomic correction commit. Keep a failed
		// refresh recoverable even when it returns a domain validation error.
		if preview.Activity.ID != "" {
			return nil, fail("internal", "correction committed but snapshot refresh failed; retry the same operation and plan")
		}
		return nil, err
	}
	return wire.FromChangePreview(preview), nil
}
