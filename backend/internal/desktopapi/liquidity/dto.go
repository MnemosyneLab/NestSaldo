package liquidity

import (
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type PolicyDTO struct {
	ID                  string          `json:"id"`
	SourceRef           SourceRefDTO    `json:"sourceRef"`
	AccessKind          string          `json:"accessKind"`
	UnlockOn            *string         `json:"unlockOn"`
	SettlementDays      *int            `json:"settlementDays"`
	DayBasis            *string         `json:"dayBasis"`
	ReceiptOnOverride   *string         `json:"receiptOnOverride"`
	NormalExitFee       *wire.MoneyView `json:"normalExitFee"`
	EarlyKind           string          `json:"earlyKind"`
	EarlySettlementDays *int            `json:"earlySettlementDays"`
	EarlyDayBasis       *string         `json:"earlyDayBasis"`
	EarlyFee            *wire.MoneyView `json:"earlyFee"`
	EarlyAmountMode     *string         `json:"earlyAmountMode"`
	EarlyGrossAmount    *wire.MoneyView `json:"earlyGrossAmount"`
	ConfirmedAt         *string         `json:"confirmedAt"`
	Note                *string         `json:"note"`
	Revision            int             `json:"revision"`
}

type ProductDTO struct {
	Symbol                string          `json:"symbol,omitempty"`
	ShortName             string          `json:"shortName,omitempty"`
	ID                    string          `json:"id"`
	AccountID             string          `json:"accountId"`
	HoldingID             string          `json:"holdingId"`
	InstrumentID          string          `json:"instrumentId"`
	Kind                  string          `json:"kind"`
	Name                  string          `json:"name"`
	Note                  *string         `json:"note"`
	Currency              string          `json:"currency"`
	Principal             wire.MoneyView  `json:"principal"`
	CurrentValue          *wire.MoneyView `json:"currentValue"`
	CurrentCostBasis      *wire.MoneyView `json:"currentCostBasis"`
	StartOn               string          `json:"startOn"`
	MaturityOn            *string         `json:"maturityOn"`
	InterestMode          string          `json:"interestMode"`
	AnnualRate            *string         `json:"annualRate"`
	MaturityInterest      *wire.MoneyView `json:"maturityInterest"`
	InterestPaidThroughOn *string         `json:"interestPaidThroughOn"`
	State                 string          `json:"state"`
	DisplayState          string          `json:"displayState"`
	Policy                PolicyDTO       `json:"policy"`
	Revision              int             `json:"revision"`
	PredecessorID         *string         `json:"predecessorId"`
	SuccessorID           *string         `json:"successorId"`
	NextAction            string          `json:"nextAction"`
}

type ProductDetailDTO struct {
	Product          ProductDTO        `json:"product"`
	PermittedActions []string          `json:"permittedActions"`
	DisabledReasons  map[string]string `json:"disabledReasons"`
}

type ProductOperationPreviewDTO struct {
	EffectiveAt       string                  `json:"effectiveAt"`
	NetWorthDelta     *wire.SignedMoneyView   `json:"netWorthDelta"`
	Kind              string                  `json:"kind"`
	NormalizedJSON    string                  `json:"normalizedJson"`
	PayloadSHA256     string                  `json:"payloadSha256"`
	ReviewedStateHash string                  `json:"reviewedStateHash"`
	LocalDate         string                  `json:"localDate"`
	Timezone          string                  `json:"timezone"`
	Warnings          []string                `json:"warnings"`
	Assumptions       []string                `json:"assumptions"`
	MissingFields     []string                `json:"missingFields"`
	Activities        []wire.ChangePreviewDTO `json:"activities"`
	CashBefore        []wire.MoneyView        `json:"cashBefore"`
	CashAfter         []wire.MoneyView        `json:"cashAfter"`
	ProductBefore     *wire.MoneyView         `json:"productBefore"`
	ProductAfter      *wire.MoneyView         `json:"productAfter"`
	NetWorthKnown     bool                    `json:"netWorthKnown"`
	DraftProductIDs   []string                `json:"draftProductIds"`
}

type ProductOperationReceiptDTO struct {
	OperationID string           `json:"operationId"`
	Kind        string           `json:"kind"`
	ProductIDs  []string         `json:"productIds"`
	ActivityIDs []string         `json:"activityIds"`
	QuoteIDs    []string         `json:"quoteIds"`
	CashAfter   []wire.MoneyView `json:"cashAfter"`
	Replayed    bool             `json:"replayed"`
	CreatedAt   string           `json:"createdAt"`
}

type ProductOperationDTO struct {
	ID                    string  `json:"id"`
	Kind                  string  `json:"kind"`
	EffectiveAt           string  `json:"effectiveAt"`
	CreatedAt             string  `json:"createdAt"`
	ReversesOperationID   *string `json:"reversesOperationId"`
	ReversedByOperationID *string `json:"reversedByOperationId"`
}

type ProductOperationPageDTO struct {
	Operations                []ProductOperationDTO      `json:"operations"`
	Next                      *string                    `json:"next"`
	LatestRecordedOperationID *string                    `json:"latestRecordedOperationId"`
	Undo                      ProductUndoAvailabilityDTO `json:"undo"`
}

type ProductUndoOperationDTO struct {
	ID          string `json:"id"`
	Kind        string `json:"kind"`
	EffectiveAt string `json:"effectiveAt"`
	CreatedAt   string `json:"createdAt"`
}
type ProductUndoAvailabilityDTO struct {
	Operation *ProductUndoOperationDTO               `json:"operation"`
	Allowed   bool                                   `json:"allowed"`
	Reason    *application.ProductUndoDisabledReason `json:"reason"`
}

func fromSourceRef(value domain.LiquiditySourceRef) SourceRefDTO {
	dto := SourceRefDTO{Kind: string(value.Kind), AccountID: value.AccountID.String()}
	if value.HoldingID != nil {
		id := value.HoldingID.String()
		dto.HoldingID = &id
	}
	if value.Currency != nil {
		currency := value.Currency.String()
		dto.Currency = &currency
	}
	return dto
}

func fromPolicy(value domain.LiquidityPolicy) PolicyDTO {
	dto := PolicyDTO{
		ID: value.ID.String(), SourceRef: fromSourceRef(value.Source), AccessKind: string(value.AccessKind),
		UnlockOn: value.UnlockOn, SettlementDays: value.SettlementDays, ReceiptOnOverride: value.ReceiptOnOverride,
		NormalExitFee: wire.FromMoneyPtr(value.NormalExitFee),
		EarlyKind:     string(value.EarlyKind), EarlySettlementDays: value.EarlySettlementDays, EarlyFee: wire.FromMoneyPtr(value.EarlyFee),
		EarlyGrossAmount: wire.FromMoneyPtr(value.EarlyGrossAmount), ConfirmedAt: wire.FormatTimePtr(value.ConfirmedAt),
		Note: value.Note, Revision: value.Revision,
	}
	if value.DayBasis != nil {
		basis := string(*value.DayBasis)
		dto.DayBasis = &basis
	}
	if value.EarlyDayBasis != nil {
		basis := string(*value.EarlyDayBasis)
		dto.EarlyDayBasis = &basis
	}
	if value.EarlyAmountMode != nil {
		mode := string(*value.EarlyAmountMode)
		dto.EarlyAmountMode = &mode
	}
	return dto
}

func fromProductDetail(value application.ProductDetail) ProductDetailDTO {
	product := ProductDTO{
		ID: value.Contract.ID.String(), AccountID: value.Contract.AccountID.String(),
		HoldingID: value.Contract.HoldingID.String(), InstrumentID: value.Contract.InstrumentID.String(),
		Symbol: value.Symbol, Kind: string(value.Contract.Kind), Name: value.Contract.Name, ShortName: value.Contract.ShortName, Note: value.Contract.Note,
		Currency: value.Contract.Currency.String(), Principal: wire.FromMoney(value.Contract.Principal),
		CurrentValue: wire.FromMoneyPtr(value.CurrentValue), CurrentCostBasis: wire.FromMoneyPtr(value.CurrentCostBasis),
		StartOn: value.Contract.StartOn, MaturityOn: value.Contract.MaturityOn, InterestMode: string(value.Contract.InterestMode),
		MaturityInterest: wire.FromMoneyPtr(value.Contract.MaturityInterest), InterestPaidThroughOn: value.Contract.InterestPaidThroughOn,
		State: string(value.Contract.State), DisplayState: string(value.DisplayState), Policy: fromPolicy(value.Policy),
		Revision: value.Contract.Revision, NextAction: nextProductAction(value),
	}
	if value.Contract.AnnualRate != nil {
		rate := value.Contract.AnnualRate.Canonical()
		product.AnnualRate = &rate
	}
	if value.PredecessorID != nil {
		id := value.PredecessorID.String()
		product.PredecessorID = &id
	}
	if value.SuccessorID != nil {
		id := value.SuccessorID.String()
		product.SuccessorID = &id
	}
	reasons := value.DisabledReasons
	if reasons == nil {
		reasons = map[string]string{}
	}
	return ProductDetailDTO{
		Product: product, PermittedActions: emptyStrings(value.PermittedActions), DisabledReasons: reasons,
	}
}

func fromPreview(value application.ProductOperationPreview) ProductOperationPreviewDTO {
	activities := make([]wire.ChangePreviewDTO, 0, len(value.Activities))
	for _, preview := range value.Activities {
		activities = append(activities, wire.FromChangePreview(preview))
	}
	drafts := make([]string, 0, len(value.DraftProductIDs))
	for _, id := range value.DraftProductIDs {
		drafts = append(drafts, id.String())
	}
	return ProductOperationPreviewDTO{
		EffectiveAt: wire.FormatTime(value.EffectiveAt), NetWorthDelta: wire.FromSignedMoneyPtr(value.NetWorthDelta),
		Kind: string(value.Kind), NormalizedJSON: value.NormalizedJSON, PayloadSHA256: value.PayloadSHA256,
		ReviewedStateHash: value.ReviewedStateHash, LocalDate: value.LocalDate, Timezone: value.Timezone,
		Warnings: emptyStrings(value.Warnings), Assumptions: emptyStrings(value.Assumptions), MissingFields: emptyStrings(value.MissingFields),
		Activities: activities, CashBefore: fromMoneyList(value.CashBefore), CashAfter: fromMoneyList(value.CashAfter),
		ProductBefore: wire.FromMoneyPtr(value.ProductBefore), ProductAfter: wire.FromMoneyPtr(value.ProductAfter),
		NetWorthKnown: value.NetWorthKnown, DraftProductIDs: drafts,
	}
}

func fromReceipt(value application.ProductOperationReceipt) ProductOperationReceiptDTO {
	productIDs := make([]string, 0, len(value.ProductIDs))
	for _, id := range value.ProductIDs {
		productIDs = append(productIDs, id.String())
	}
	activityIDs := make([]string, 0, len(value.ActivityIDs))
	for _, id := range value.ActivityIDs {
		activityIDs = append(activityIDs, id.String())
	}
	quoteIDs := make([]string, 0, len(value.QuoteIDs))
	for _, id := range value.QuoteIDs {
		quoteIDs = append(quoteIDs, id.String())
	}
	return ProductOperationReceiptDTO{
		OperationID: value.OperationID.String(), Kind: string(value.Kind), ProductIDs: productIDs,
		ActivityIDs: activityIDs, QuoteIDs: quoteIDs, CashAfter: fromMoneyList(value.CashAfter),
		Replayed: value.Replayed, CreatedAt: wire.FormatTime(value.CreatedAt),
	}
}

func fromOperation(value domain.ProductOperation) ProductOperationDTO {
	dto := ProductOperationDTO{ID: value.ID.String(), Kind: string(value.Kind), EffectiveAt: wire.FormatTime(value.EffectiveAt), CreatedAt: wire.FormatTime(value.CreatedAt)}
	if value.ReversesOperationID != nil {
		id := value.ReversesOperationID.String()
		dto.ReversesOperationID = &id
	}
	return dto
}

func fromMoneyList(values []domain.Money) []wire.MoneyView {
	result := make([]wire.MoneyView, 0, len(values))
	for _, value := range values {
		result = append(result, wire.FromMoney(value))
	}
	return result
}

func emptyStrings(values []string) []string {
	if values == nil {
		return []string{}
	}
	return values
}

func nextProductAction(value application.ProductDetail) string {
	if value.DisplayState == domain.ProductDisplayDueUnconfirmed {
		return "confirm_receipt"
	}
	if len(value.PermittedActions) == 0 {
		return ""
	}
	return value.PermittedActions[0]
}

// FromProductOperationPreview reuses the GUI result contract without a bound mutation.
func FromProductOperationPreview(value application.ProductOperationPreview) ProductOperationPreviewDTO {
	return fromPreview(value)
}

// FromProductOperationReceipt converts immutable business evidence.
func FromProductOperationReceipt(value application.ProductOperationReceipt) ProductOperationReceiptDTO {
	return fromReceipt(value)
}

// FromProductDetail exposes the existing GUI projection to dedicated adapters.
func FromProductDetail(value application.ProductDetail) ProductDetailDTO {
	return fromProductDetail(value)
}

type ProductTermsReceiptDTO struct {
	MutationID string     `json:"mutationId"`
	Product    ProductDTO `json:"product"`
	RecordedAt string     `json:"recordedAt"`
	Replayed   bool       `json:"replayed"`
}

func FromProductTermsReceipt(value domain.ProductTermsReceipt) ProductTermsReceiptDTO {
	product := fromProductDetail(application.ProductDetail{Contract: value.Contract, Policy: value.Policy, CurrentValue: value.CurrentValue, DisplayState: value.DisplayState, PredecessorID: value.Contract.RenewedFromID, SuccessorID: value.SuccessorID, PermittedActions: value.PermittedActions}).Product
	return ProductTermsReceiptDTO{MutationID: value.MutationID.String(), Product: product, RecordedAt: wire.FormatTime(value.RecordedAt), Replayed: value.Replayed}
}

type ProductValuationPreviewDTO struct {
	Command            application.ProductValuationCommand `json:"command"`
	CurrentValueBefore *wire.MoneyView                     `json:"currentValueBefore"`
	CurrentValueAfter  *wire.MoneyView                     `json:"currentValueAfter"`
	NetWorthKnown      bool                                `json:"netWorthKnown"`
	NetWorthDelta      *wire.SignedMoneyView               `json:"netWorthDelta"`
	ReviewedStateHash  string                              `json:"reviewedStateHash"`
}

func FromProductValuationPreview(value application.ProductValuationPreview) ProductValuationPreviewDTO {
	return ProductValuationPreviewDTO{Command: value.Command, CurrentValueBefore: wire.FromMoneyPtr(value.Before), CurrentValueAfter: wire.FromMoneyPtr(value.After), NetWorthKnown: value.NetWorthDelta != nil, NetWorthDelta: wire.FromSignedMoneyPtr(value.NetWorthDelta), ReviewedStateHash: value.ReviewedStateHash}
}

type ProductValuationReceiptDTO struct {
	OperationID string         `json:"operationId"`
	ProductID   string         `json:"productId"`
	QuoteID     string         `json:"quoteId"`
	Amount      wire.MoneyView `json:"amount"`
	ObservedAt  string         `json:"observedAt"`
	RecordedAt  string         `json:"recordedAt"`
	Replayed    bool           `json:"replayed"`
}

func FromProductValuationReceipt(value application.ProductValuationReceipt) ProductValuationReceiptDTO {
	return ProductValuationReceiptDTO{OperationID: value.OperationID.String(), ProductID: value.ProductID.String(), QuoteID: value.QuoteID.String(), Amount: wire.FromMoney(value.Amount), ObservedAt: wire.FormatTime(value.ObservedAt), RecordedAt: wire.FormatTime(value.RecordedAt), Replayed: value.Replayed}
}

// FromOverview adapts a captured application result without another DB read.
