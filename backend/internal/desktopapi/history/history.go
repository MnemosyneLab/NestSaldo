// Package history adapts internal/application.Service's History/Timeline,
// Starting Point, Record change, Undo/Fix, and daily-snapshot surface for
// the Desktop IPC boundary. The change-command union (command.go) is the
// typed boundary between frontend requests and domain commands.
package history

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/preview"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type Service struct {
	app         *application.Service
	repeatPlans preview.Store[repeatPlan]
	ledgerPlans preview.Store[ledgerPlan]
}

func NewService(app *application.Service) *Service {
	return &Service{app: app}
}

// HistoryOriginDTO mirrors domain.HistoryOrigin.
type HistoryOriginDTO struct {
	ID          string `json:"id"`
	HouseholdID string `json:"householdId"`
	Timezone    string `json:"timezone"`
	StartedAt   string `json:"startedAt"`
	CreatedAt   string `json:"createdAt"`
}

func fromHistoryOrigin(value domain.HistoryOrigin) HistoryOriginDTO {
	return HistoryOriginDTO{
		ID: value.ID.String(), HouseholdID: value.HouseholdID.String(), Timezone: value.Timezone,
		StartedAt: wire.FormatTime(value.StartedAt), CreatedAt: wire.FormatTime(value.CreatedAt),
	}
}

func (s *Service) HistoryOrigin(ctx context.Context) (*HistoryOriginDTO, error) {
	origin, err := s.app.HistoryOrigin(ctx)
	if err != nil {
		return nil, apierror.Wrap(err)
	}
	if origin == nil {
		if _, err := s.app.Household(ctx); err == nil {
			return nil, apierror.Wrap(&domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"})
		}
		return nil, nil
	}
	dto := fromHistoryOrigin(*origin)
	return &dto, nil
}

// resolveHistoryContext re-derives both the current Household ID and the
// immutable Origin timezone from server-side state. The frontend may submit a
// local wall-clock pair, but it never gets to choose the timezone used to turn
// that pair into an instant.
func (s *Service) resolveHistoryContext(ctx context.Context) (domain.HouseholdID, string, error) {
	origin, err := s.app.HistoryOrigin(ctx)
	if err != nil {
		return "", "", err
	}
	if origin == nil {
		return "", "", &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
	}
	household, err := s.app.Household(ctx)
	if err != nil {
		return "", "", err
	}
	return household.ID, origin.Timezone, nil
}

// resolveHouseholdID is used by the daily-snapshot maintenance endpoints,
// which do not accept local change timestamps and therefore do not need the
// Origin timezone.
func (s *Service) resolveHouseholdID(ctx context.Context) (domain.HouseholdID, error) {
	household, err := s.app.Household(ctx)
	if err != nil {
		return "", err
	}
	return household.ID, nil
}

func (s *Service) PreviewChange(ctx context.Context, request ChangeCommandRequest) (wire.ChangePreviewDTO, error) {
	householdID, originTimezone, err := s.resolveHistoryContext(ctx)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	command, err := request.ToCommand(householdID, originTimezone)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	preview, err := s.app.PreviewChange(ctx, command)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	if err := s.app.ValidateReconciliationCommandLink(ctx, request.ReconciliationLink, command, preview); err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	return wire.FromReviewedChangePreview(preview), nil
}

func (s *Service) RecordChange(ctx context.Context, request ChangeCommandRequest) (wire.ChangePreviewDTO, error) {
	return s.commitChangeRequest(ctx, request)
}

func (s *Service) commitChangeRequest(ctx context.Context, request ChangeCommandRequest) (wire.ChangePreviewDTO, error) {
	householdID, originTimezone, err := s.resolveHistoryContext(ctx)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	command, err := request.ToCommand(householdID, originTimezone)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	mutationID, payloadHash, err := request.MutationEnvelope()
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	preview, err := s.app.RecordChangeWithMutation(domain.WithReconciliationLink(ctx, request.ReconciliationLink), command, mutationID, payloadHash)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	return wire.FromChangePreview(preview), nil
}

func (s *Service) UndoChange(ctx context.Context, activityID string) (wire.ChangePreviewDTO, error) {
	id, err := domain.ParseActivityID(activityID)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	preview, err := s.app.UndoChange(ctx, id)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	return wire.FromChangePreview(preview), nil
}

// PreviewFixChange is FixChange's read-only counterpart, giving the Fix
// form the same "preview, then confirm" UX every other change kind gets:
// it returns the replacement ChangePreview
// FixChange would commit, computed by inverting the original Activity's
// effects first, so the previewed number is not double-counted against
// the original Activity that Confirm will actually remove.
func (s *Service) PreviewFixChange(ctx context.Context, activityID string, replacement ChangeCommandRequest) (wire.ChangePreviewDTO, error) {
	if replacement.ReconciliationLink != nil || replacement.Kind == ChangePositionImport {
		return wire.ChangePreviewDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrInvalidChange, Field: "replacement", Message: "use linked recording or a current target correction; position import is not a historical replacement"})
	}
	id, err := domain.ParseActivityID(activityID)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	householdID, originTimezone, err := s.resolveHistoryContext(ctx)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	command, err := replacement.ToCommand(householdID, originTimezone)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	preview, err := s.app.PreviewFixChange(ctx, id, command)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	return wire.FromReviewedChangePreview(preview), nil
}

func (s *Service) FixChange(ctx context.Context, activityID string, replacement ChangeCommandRequest) (wire.ChangePreviewDTO, error) {
	if replacement.ReconciliationLink != nil || replacement.Kind == ChangePositionImport {
		return wire.ChangePreviewDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrInvalidChange, Field: "replacement", Message: "use linked recording or a current target correction; position import is not a historical replacement"})
	}
	id, err := domain.ParseActivityID(activityID)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	householdID, originTimezone, err := s.resolveHistoryContext(ctx)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	command, err := replacement.ToCommand(householdID, originTimezone)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	mutationID, payloadHash, err := replacement.MutationEnvelope()
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	preview, err := s.app.FixChangeWithMutation(ctx, id, command, mutationID, payloadHash)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	return wire.FromChangePreview(preview), nil
}

func (s *Service) Activity(ctx context.Context, activityID string) (wire.ActivityDTO, error) {
	id, err := domain.ParseActivityID(activityID)
	if err != nil {
		return wire.ActivityDTO{}, apierror.Wrap(err)
	}
	activity, err := s.app.Activity(ctx, id)
	if err != nil {
		return wire.ActivityDTO{}, apierror.Wrap(err)
	}
	return wire.FromActivity(activity), nil
}

// ActivityQueryRequest mirrors domain.ActivityQuery.
type ActivityQueryRequest struct {
	AccountID        *string  `json:"accountId,omitempty"`
	InstrumentID     *string  `json:"instrumentId,omitempty"`
	Kinds            []string `json:"kinds,omitempty"`
	FromLocalDate    string   `json:"fromLocalDate,omitempty"`
	ToLocalDate      string   `json:"toLocalDate,omitempty"`
	AfterEffectiveAt string   `json:"afterEffectiveAt,omitempty"`
	AfterCreatedAt   string   `json:"afterCreatedAt,omitempty"`
	AfterID          string   `json:"afterId,omitempty"`
	AnchorID         string   `json:"anchorId,omitempty"`
	Newer            bool     `json:"newer,omitempty"`
	Limit            int      `json:"limit,omitempty"`
}

func (r ActivityQueryRequest) toDomain() (domain.ActivityQuery, error) {
	query := domain.ActivityQuery{FromLocalDate: r.FromLocalDate, ToLocalDate: r.ToLocalDate, Limit: r.Limit}
	if r.AccountID != nil {
		id, err := domain.ParseAccountID(*r.AccountID)
		if err != nil {
			return domain.ActivityQuery{}, err
		}
		query.AccountID = &id
	}
	if r.InstrumentID != nil {
		id, err := domain.ParseInstrumentID(*r.InstrumentID)
		if err != nil {
			return domain.ActivityQuery{}, err
		}
		query.InstrumentID = &id
	}
	for _, kind := range r.Kinds {
		parsed, err := domain.ParseActivityKind(kind)
		if err != nil {
			return domain.ActivityQuery{}, err
		}
		query.Kinds = append(query.Kinds, parsed)
	}
	if r.AfterID != "" || r.AfterEffectiveAt != "" || r.AfterCreatedAt != "" {
		if r.AfterID == "" || r.AfterEffectiveAt == "" || r.AfterCreatedAt == "" {
			return domain.ActivityQuery{}, &domain.Error{Code: domain.ErrValidation, Field: "cursor", Message: "the activity cursor is incomplete"}
		}
		id, err := domain.ParseActivityID(r.AfterID)
		if err != nil {
			return domain.ActivityQuery{}, err
		}
		effectiveAt, err := wire.ParseTime(r.AfterEffectiveAt)
		if err != nil {
			return domain.ActivityQuery{}, err
		}
		createdAt, err := wire.ParseTime(r.AfterCreatedAt)
		if err != nil {
			return domain.ActivityQuery{}, err
		}
		query.After = &domain.ActivityCursor{EffectiveAt: effectiveAt, CreatedAt: createdAt, ID: id}
	}
	if r.AnchorID != "" {
		id, err := domain.ParseActivityID(r.AnchorID)
		if err != nil {
			return domain.ActivityQuery{}, err
		}
		if query.After != nil {
			return domain.ActivityQuery{}, &domain.Error{Code: domain.ErrValidation, Field: "cursor", Message: "an anchored page cannot also specify a cursor"}
		}
		query.AnchorID = &id
	}
	if r.Newer && query.After == nil {
		return domain.ActivityQuery{}, &domain.Error{Code: domain.ErrValidation, Field: "cursor", Message: "a newer page requires a cursor"}
	}
	query.Newer = r.Newer
	return query, nil
}

func (s *Service) ListActivityPage(ctx context.Context, request ActivityQueryRequest) (wire.ActivityPageDTO, error) {
	query, err := request.toDomain()
	if err != nil {
		return wire.ActivityPageDTO{}, apierror.Wrap(err)
	}
	page, err := s.app.ListActivityPage(ctx, query)
	if err != nil {
		return wire.ActivityPageDTO{}, apierror.Wrap(err)
	}
	statuses, err := s.app.RepeatSourceStatuses(ctx, page.Activities)
	if err != nil {
		return wire.ActivityPageDTO{}, apierror.Wrap(err)
	}
	dto := wire.FromActivityPage(page)
	var scopedAccount *domain.Account
	if query.AccountID != nil && len(page.Activities) > 0 {
		accounts, err := s.app.ListAccounts(ctx, domain.AccountFilter{
			AccountIDs: []domain.AccountID{*query.AccountID}, IncludeArchived: true,
		})
		if err != nil {
			return wire.ActivityPageDTO{}, apierror.Wrap(err)
		}
		if len(accounts) > 0 {
			scopedAccount = &accounts[0].Account
		}
	}
	for i := range dto.Activities {
		status := statuses[page.Activities[i].ID]
		dto.Activities[i].RepeatEligible = status == "eligible"
		if status != "eligible" {
			dto.Activities[i].RepeatIneligibleReason = status
		}
		if scopedAccount != nil {
			dto.Activities[i].AccountChange = activityAccountChange(page.Activities[i], *scopedAccount)
		}
	}
	return dto, nil
}

func activityAccountChange(activity domain.Activity, account domain.Account) *wire.MoneyView {
	type signedMoney struct {
		amount   decimal.Decimal
		currency domain.CurrencyCode
	}
	liability := account.BalanceSheetRole == domain.RoleLiability
	var signed []signedMoney
	for _, effect := range activity.Effects {
		if effect.AccountID == nil || *effect.AccountID != account.ID || effect.Money == nil {
			continue
		}
		isPositive := (liability && effect.Direction == domain.EffectRemoved) ||
			(!liability && effect.Direction == domain.EffectAdded)
		amt := effect.Money.Amount().Abs()
		if !isPositive {
			amt = amt.Neg()
		}
		signed = append(signed, signedMoney{amount: amt, currency: effect.Money.Currency()})
	}
	if len(signed) == 0 {
		return nil
	}
	if len(signed) == 1 {
		return &wire.MoneyView{Amount: signed[0].amount.String(), Currency: string(signed[0].currency)}
	}
	targetCurrency := signed[0].currency
	for _, item := range signed {
		if item.currency == account.DefaultCurrency {
			targetCurrency = account.DefaultCurrency
			break
		}
	}
	total := decimal.Zero
	for _, item := range signed {
		if item.currency == targetCurrency {
			total = total.Add(item.amount)
		}
	}
	return &wire.MoneyView{Amount: total.String(), Currency: string(targetCurrency)}
}

// DailySnapshotStateDTO mirrors domain.DailySnapshotState.
type DailySnapshotStateDTO struct {
	HouseholdID           string  `json:"householdId"`
	DirtyFrom             *string `json:"dirtyFrom,omitempty"`
	LastCompletedClosedOn *string `json:"lastCompletedClosedOn,omitempty"`
}

func (s *Service) DailySnapshotState(ctx context.Context, _ string) (DailySnapshotStateDTO, error) {
	id, err := s.resolveHouseholdID(ctx)
	if err != nil {
		return DailySnapshotStateDTO{}, apierror.Wrap(err)
	}
	state, err := s.app.DailySnapshotState(ctx, id)
	if err != nil {
		return DailySnapshotStateDTO{}, apierror.Wrap(err)
	}
	return DailySnapshotStateDTO{HouseholdID: state.HouseholdID.String(), DirtyFrom: state.DirtyFrom, LastCompletedClosedOn: state.LastCompletedClosedOn}, nil
}

func (s *Service) RebuildHistoricalSnapshots(ctx context.Context, startDate, endDate string) (int, error) {
	count, err := s.app.RebuildHistoricalSnapshots(ctx, startDate, endDate)
	return count, apierror.Wrap(err)
}
