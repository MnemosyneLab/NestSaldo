package history

import (
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/catalog"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

const changeCashBalance ChangeCommandKind = "cash_balance"

var nativeCommandKinds = []ChangeCommandKind{
	ChangeMoneyAdded, ChangeMoneyRemoved, ChangeCashTransfer, ChangeFXConversion,
	ChangeValueUpdate, changeCashBalance, ChangeDebtDraw, ChangeDebtPayment, ChangeCardOverpaymentReturn,
	ChangeTrade, ChangeCashDividend, ChangePositionImport, ChangePositionTransfer, ChangePositionAdjustment,
}

type ledgerInstrument struct {
	ID               string  `json:"id"`
	SearchLabel      string  `json:"searchLabel"`
	FullName         string  `json:"fullName"`
	ShortName        string  `json:"shortName,omitempty"`
	Symbol           *string `json:"symbol,omitempty"`
	ProviderSymbol   *string `json:"providerSymbol,omitempty"`
	MarketCode       *string `json:"marketCode,omitempty"`
	Type             string  `json:"type"`
	QuoteCurrency    string  `json:"quoteCurrency"`
	QuantityUnit     string  `json:"quantityUnit"`
	Archived         bool    `json:"archived"`
	ManagedProductID string  `json:"managedProductId,omitempty"`
	IconKey          string  `json:"iconKey,omitempty"`
	UsesTypeIcon     bool    `json:"usesTypeIcon,omitempty"`
}

type ledgerHolding struct {
	wire.HoldingDTO
	ManagedProductID string `json:"managedProductId,omitempty"`
}

type LedgerOptionsDTO struct {
	Accounts                 []wire.AccountRecordDTO `json:"accounts"`
	Instruments              []ledgerInstrument      `json:"instruments"`
	Holdings                 []ledgerHolding         `json:"holdings"`
	InstrumentTypes          []string                `json:"instrumentTypes"`
	Currencies               []string                `json:"currencies"`
	ActivityKinds            []string                `json:"activityKinds"`
	CommandKinds             []ChangeCommandKind     `json:"commandKinds"`
	MoneyInReasons           []string                `json:"moneyInReasons"`
	MoneyOutReasons          []string                `json:"moneyOutReasons"`
	RecordedIncomeReasons    []string                `json:"recordedIncomeReasons"`
	RecordedSpendingReasons  []string                `json:"recordedSpendingReasons"`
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
	instruments, err := s.ledgerInstrumentOptions(ctx)
	if err != nil {
		return LedgerOptionsDTO{}, apierror.Wrap(err)
	}
	positions, err := s.ledgerHoldingOptions(ctx, accounts, instruments)
	if err != nil {
		return LedgerOptionsDTO{}, apierror.Wrap(err)
	}
	kinds := domain.AllActivityKinds()
	activityKinds := make([]string, len(kinds))
	for i, kind := range kinds {
		activityKinds[i] = string(kind)
	}
	choices := catalog.NewService().Catalog()
	return LedgerOptionsDTO{
		Accounts: accounts, Instruments: instruments, Holdings: positions, InstrumentTypes: choices.InstrumentTypes, Currencies: choices.Currencies,
		ActivityKinds: activityKinds, CommandKinds: slices.Clone(nativeCommandKinds),
		MoneyInReasons: choices.MoneyInReasons, MoneyOutReasons: choices.MoneyOutReasons, ValueUpdateReasons: choices.ValueUpdateReasons,
		RecordedIncomeReasons:    recordedReasons(choices.MoneyInReasons, domain.ActivityCashIn, domain.BucketIncome),
		RecordedSpendingReasons:  recordedReasons(choices.MoneyOutReasons, domain.ActivityCashOut, domain.BucketSpending),
		LiabilityIncreaseReasons: slices.DeleteFunc(choices.LiabilityIncreaseReasons, isCardReason),
		LiabilityDecreaseReasons: slices.DeleteFunc(choices.LiabilityDecreaseReasons, isCardReason),
		BaseCurrency:             household.BaseCurrency.String(), Timezone: origin.Timezone,
		HistoryStartDate: origin.StartedAt.In(location).Format(time.DateOnly), Today: time.Now().In(location).Format(time.DateOnly),
	}, nil
}

func recordedReasons(reasons []string, kind domain.ActivityKind, bucket domain.AttributionBucket) []string {
	return slices.DeleteFunc(slices.Clone(reasons), func(reason string) bool {
		return application.OrdinaryCashFlowBucket(kind, domain.ActivityReason(reason)) != bucket
	})
}

func (s *Service) ledgerInstrumentOptions(ctx context.Context) ([]ledgerInstrument, error) {
	instruments, err := s.app.ListInstruments(ctx, true)
	if err != nil {
		return nil, err
	}
	managed, err := s.app.InstrumentProductOwnership(ctx)
	if err != nil {
		return nil, err
	}
	labels := make([]ledgerInstrument, 0, len(instruments))
	for _, item := range instruments {
		iconKey := wire.StringFromPtr(item.IconKey)
		usesTypeIcon := iconKey == ""
		if iconKey == "" {
			iconKey = domain.DefaultInstrumentIcon(item.Type)
		}
		labels = append(labels, ledgerInstrument{
			ID: item.ID.String(), SearchLabel: item.SelectionLabel(), FullName: item.Name, ShortName: item.ShortName,
			Symbol: item.Symbol, ProviderSymbol: item.ProviderSymbol, MarketCode: item.MarketCode, Type: string(item.Type), QuoteCurrency: item.QuoteCurrency.String(),
			QuantityUnit: item.QuantityUnit, Archived: item.ArchivedAt != nil, ManagedProductID: managed[item.ID.String()],
			IconKey: iconKey, UsesTypeIcon: usesTypeIcon,
		})
	}
	return labels, nil
}

func (s *Service) ledgerHoldingOptions(ctx context.Context, accounts []wire.AccountRecordDTO, instruments []ledgerInstrument) ([]ledgerHolding, error) {
	ids := make([]domain.AccountID, 0, len(accounts))
	for _, record := range accounts {
		if record.Account.TrackingMode == string(domain.TrackingHoldings) {
			ids = append(ids, domain.AccountID(record.Account.ID))
		}
	}
	byAccount, err := s.app.HoldingsByAccounts(ctx, ids)
	if err != nil {
		return nil, err
	}
	managed := make(map[string]string, len(instruments))
	for _, item := range instruments {
		if item.ManagedProductID != "" {
			managed[item.ID] = item.ManagedProductID
		}
	}
	result := make([]ledgerHolding, 0)
	for _, id := range ids {
		for _, position := range byAccount[id] {
			result = append(result, ledgerHolding{HoldingDTO: wire.FromHolding(position), ManagedProductID: managed[position.InstrumentID.String()]})
		}
	}
	return result, nil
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
	draft, undoOnly, err := s.nativeAmendmentDraft(ctx, activity)
	if err != nil {
		return LedgerDetailDTO{}, apierror.Wrap(err)
	}
	if canAmend && draft != nil {
		result.UndoEligible = true
		if !undoOnly {
			result.FixEligible, result.FixDraft = true, draft
		}
	}
	status := statuses[id]
	if status == "eligible" && draft != nil && !undoOnly {
		result.RepeatEligible, result.RepeatDraft = true, draft
	} else {
		result.RepeatIneligibleReason = status
	}
	return result, nil
}

// A legacy card cash reconciliation stays reversible, but the native editor
// only offers new card transactions and absolute debt balance corrections.
func (s *Service) nativeAmendmentDraft(ctx context.Context, activity domain.Activity) (draft *ChangeCommandRequest, undoOnly bool, err error) {
	draft = nativeChangeDraft(activity)
	if draft == nil {
		return nil, false, nil
	}
	cardTransaction := isCardReason(draft.Reason)
	legacyReconciliation := draft.Reason == string(domain.ReasonReconciliation) &&
		(draft.Kind == ChangeMoneyAdded || draft.Kind == ChangeMoneyRemoved)
	if !cardTransaction && !legacyReconciliation {
		return draft, false, nil
	}
	cardType := domain.TypeCreditCard
	records, err := s.app.ListAccounts(ctx, domain.AccountFilter{AccountType: &cardType, IncludeArchived: legacyReconciliation})
	if err != nil {
		return nil, false, err
	}
	for _, record := range records {
		card := record.Account
		if card.ID.String() == draft.AccountID && card.TrackingMode == domain.TrackingBalance && card.IsLiability() {
			return draft, legacyReconciliation, nil
		}
	}
	if cardTransaction {
		// Older ledgers can contain purchase and refund reasons on other liabilities.
		return nil, false, nil
	}
	return draft, false, nil
}
