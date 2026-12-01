package history

import (
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/catalog"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

const changeCashBalance ChangeCommandKind = "cash_balance"

var nativeCommandKinds = []ChangeCommandKind{
	ChangeMoneyAdded, ChangeMoneyRemoved, ChangeCashTransfer, ChangeFXConversion,
	ChangeValueUpdate, changeCashBalance, ChangeDebtDraw, ChangeDebtPayment,
}

type ledgerInstrument struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

type LedgerOptionsDTO struct {
	Accounts                 []wire.AccountRecordDTO `json:"accounts"`
	Instruments              []ledgerInstrument      `json:"instruments"`
	Currencies               []string                `json:"currencies"`
	ActivityKinds            []string                `json:"activityKinds"`
	CommandKinds             []ChangeCommandKind     `json:"commandKinds"`
	MoneyInReasons           []string                `json:"moneyInReasons"`
	MoneyOutReasons          []string                `json:"moneyOutReasons"`
	ValueUpdateReasons       []string                `json:"valueUpdateReasons"`
	LiabilityIncreaseReasons []string                `json:"liabilityIncreaseReasons"`
	LiabilityDecreaseReasons []string                `json:"liabilityDecreaseReasons"`
	BaseCurrency             string                  `json:"baseCurrency"`
	Timezone                 string                  `json:"timezone"`
	HistoryStartDate         string                  `json:"historyStartDate"`
	Today                    string                  `json:"today"`
}

func (s *Service) LedgerOptions(ctx context.Context) (LedgerOptionsDTO, error) {
	accounts, err := account.NewService(s.app).ListAccounts(ctx, account.AccountFilterRequest{IncludeArchived: true})
	if err != nil {
		return LedgerOptionsDTO{}, err
	}
	household, err := s.app.Household(ctx)
	if err != nil {
		return LedgerOptionsDTO{}, apierror.Wrap(err)
	}
	origin, err := s.app.HistoryOrigin(ctx)
	if err != nil {
		return LedgerOptionsDTO{}, apierror.Wrap(err)
	}
	if origin == nil {
		return LedgerOptionsDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"})
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return LedgerOptionsDTO{}, apierror.Wrap(err)
	}
	instruments, err := s.app.ListInstruments(ctx, true)
	if err != nil {
		return LedgerOptionsDTO{}, apierror.Wrap(err)
	}
	labels := make([]ledgerInstrument, 0, len(instruments))
	for _, instrument := range instruments {
		labels = append(labels, ledgerInstrument{ID: instrument.ID.String(), Name: instrument.SelectionLabel()})
	}
	kinds := domain.AllActivityKinds()
	activityKinds := make([]string, len(kinds))
	for i, kind := range kinds {
		activityKinds[i] = string(kind)
	}
	choices := catalog.NewService().Catalog()
	return LedgerOptionsDTO{
		Accounts: accounts, Instruments: labels, Currencies: choices.Currencies,
		ActivityKinds: activityKinds, CommandKinds: slices.Clone(nativeCommandKinds),
		MoneyInReasons: choices.MoneyInReasons, MoneyOutReasons: choices.MoneyOutReasons, ValueUpdateReasons: choices.ValueUpdateReasons,
		LiabilityIncreaseReasons: slices.DeleteFunc(choices.LiabilityIncreaseReasons, isCardReason),
		LiabilityDecreaseReasons: slices.DeleteFunc(choices.LiabilityDecreaseReasons, isCardReason),
		BaseCurrency:             household.BaseCurrency.String(), Timezone: origin.Timezone,
		HistoryStartDate: origin.StartedAt.In(location).Format(time.DateOnly), Today: time.Now().In(location).Format(time.DateOnly),
	}, nil
}

func isCardReason(value string) bool {
	return value == string(domain.ReasonCardPurchase) || value == string(domain.ReasonCardRefund)
}

type LedgerDetailDTO struct {
	wire.ActivityDTO
	UndoEligible bool                  `json:"undoEligible"`
	FixEligible  bool                  `json:"fixEligible"`
	ReversedByID *string               `json:"reversedById,omitempty"`
	FixDraft     *ChangeCommandRequest `json:"fixDraft,omitempty"`
	RepeatDraft  *ChangeCommandRequest `json:"repeatDraft,omitempty"`
}

func (s *Service) LedgerDetail(ctx context.Context, rawID string) (LedgerDetailDTO, error) {
	id, err := domain.ParseActivityID(rawID)
	if err != nil {
		return LedgerDetailDTO{}, apierror.Wrap(err)
	}
	activity, err := s.app.Activity(ctx, id)
	if err != nil {
		return LedgerDetailDTO{}, apierror.Wrap(err)
	}
	statuses, err := s.app.RepeatSourceStatuses(ctx, []domain.Activity{activity})
	if err != nil {
		return LedgerDetailDTO{}, apierror.Wrap(err)
	}
	canAmend, reversedBy, err := s.app.ActivityAmendment(ctx, activity)
	if err != nil {
		return LedgerDetailDTO{}, apierror.Wrap(err)
	}
	result := LedgerDetailDTO{ActivityDTO: wire.FromActivity(activity)}
	if reversedBy != nil {
		value := reversedBy.String()
		result.ReversedByID = &value
	}
	draft := nativeChangeDraft(activity)
	if canAmend && draft != nil {
		result.UndoEligible, result.FixEligible, result.FixDraft = true, true, draft
	}
	status := statuses[id]
	if status == "eligible" && draft != nil {
		result.RepeatEligible, result.RepeatDraft = true, draft
	} else {
		result.RepeatIneligibleReason = status
	}
	return result, nil
}
