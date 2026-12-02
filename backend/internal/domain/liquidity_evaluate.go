package domain

import (
	"time"

	"github.com/shopspring/decimal"
)

// LiquiditySource is one current-valuation component fed into availability.
type LiquiditySource struct {
	Ref                 LiquiditySourceRef
	AccountID           AccountID
	ProductID           *ProductContractID
	DisplayName         string
	NativeCurrency      CurrencyCode
	CurrentNativeValue  *Money
	CurrentBaseValue    *decimal.Decimal // Exact current valuation from the same FX capture.
	CurrentNativeAmount string           // Exact valuation; CurrentNativeValue is its display projection.
	ValueAsOf           *time.Time
	PriceEvidence       *QuoteEvidenceView
	FXEvidence          *QuoteEvidenceView
	IncludeInNetWorth   bool
	Archived            bool
	Liability           bool
	QuantityZero        bool
	AccountType         AccountType
	TrackingMode        TrackingMode
	InstrumentType      *InstrumentType
	Managed             bool
	Contract            *ProductContract
	ExplicitPolicy      *LiquidityPolicy
}

type LiquidityRoute struct {
	Kind           RouteKind
	EligibleOn     *string
	ReceiptOn      *string
	GrossNative    *Money
	FeeNative      *Money
	NetNative      *Money
	Status         CompletenessStatus
	AmountBasis    string
	ActionRequired string
	Assumptions    []LiquidityAssumption
	MissingReasons []string
}

type LiquiditySourceResult struct {
	Ref                LiquiditySourceRef
	SourceKey          string
	AccountID          AccountID
	ProductID          *ProductContractID
	DisplayName        string
	NativeCurrency     CurrencyCode
	CurrentNativeValue *Money
	ValueAsOf          *time.Time
	PriceEvidence      *QuoteEvidenceView
	FXEvidence         *QuoteEvidenceView
	Policy             *LiquidityPolicy
	ContractState      *ProductContractState
	DisplayState       ProductDisplayState
	NormalRoute        *LiquidityRoute
	Reasons            []string
	Assumptions        []LiquidityAssumption
	Excluded           bool
	DueUnconfirmed     bool
}

func evaluateProductSchedule(today string, source LiquiditySource) (LiquiditySourceResult, error) {
	result := LiquiditySourceResult{
		Ref:                source.Ref,
		SourceKey:          source.Ref.Key(),
		AccountID:          source.AccountID,
		ProductID:          source.ProductID,
		DisplayName:        source.DisplayName,
		NativeCurrency:     source.NativeCurrency,
		CurrentNativeValue: source.CurrentNativeValue,
		ValueAsOf:          source.ValueAsOf,
		PriceEvidence:      source.PriceEvidence,
		FXEvidence:         source.FXEvidence,
	}
	if source.Archived || source.Liability || source.QuantityZero {
		result.Excluded = true
		result.Reasons = append(result.Reasons, "source is archived, a liability, or has zero quantity")
		return result, nil
	}
	if source.ExplicitPolicy == nil || source.ExplicitPolicy.Validate(true) != nil {
		return result, nil
	}
	policy := *source.ExplicitPolicy
	result.Policy = &policy
	if source.Contract != nil {
		state := source.Contract.State
		result.ContractState = &state
	}
	if policy.AccessKind == AccessExcluded {
		result.Excluded = true
		result.DisplayState = ProductDisplayLocked
		result.Reasons = append(result.Reasons, "explicitly excluded from short-term access")
		result.Assumptions = appendUniqueAssumption(result.Assumptions, AssumptionExcludedShortTerm)
		return result, nil
	}
	normal, err := buildNormalRoute(today, source, policy)
	if err != nil {
		return LiquiditySourceResult{}, err
	}
	result.NormalRoute = normal
	due := productReceiptUnconfirmed(source.Contract, policy, today, normal)
	result.DueUnconfirmed = due
	result.DisplayState = deriveDisplayState(source, policy, today, due, normal)
	if due {
		result.Assumptions = appendUniqueAssumption(result.Assumptions, AssumptionDueUnconfirmed)
		result.Reasons = append(result.Reasons, "due — receipt unconfirmed")
	}
	return result, nil
}

// ProductAvailabilityState shares receipt timing with the upcoming product checks.
func ProductAvailabilityState(contract ProductContract, policy LiquidityPolicy, today string) (ProductDisplayState, error) {
	source := LiquiditySource{Managed: true, Contract: &contract}
	normal, err := buildNormalRoute(today, source, policy)
	if err != nil {
		return "", err
	}
	return deriveDisplayState(source, policy, today, productReceiptUnconfirmed(&contract, policy, today, normal), normal), nil
}

func productReceiptUnconfirmed(contract *ProductContract, policy LiquidityPolicy, today string, normal *LiquidityRoute) bool {
	return contract != nil && contract.State == ProductStateOpen &&
		(contract.MaturityOn != nil || policy.ReceiptOnOverride != nil) &&
		policy.AccessKind != AccessUnknown && policy.AccessKind != AccessExcluded &&
		normal != nil && normal.ReceiptOn != nil && compareCivilDates(*normal.ReceiptOn, today) <= 0
}

func deriveDisplayState(source LiquiditySource, policy LiquidityPolicy, today string, due bool, normal *LiquidityRoute) ProductDisplayState {
	if source.Contract != nil {
		switch source.Contract.State {
		case ProductStateSettled:
			return ProductDisplaySettled
		case ProductStateCancelled:
			return ProductDisplayCancelled
		}
	}
	if due {
		return ProductDisplayDueUnconfirmed
	}
	if policy.AccessKind == AccessExcluded {
		return ProductDisplayLocked
	}
	if normal != nil && normal.EligibleOn != nil && compareCivilDates(today, *normal.EligibleOn) < 0 {
		return ProductDisplayLocked
	}
	if policy.AccessKind == AccessUnknown || normal == nil || normal.ReceiptOn == nil {
		return ProductDisplayNeedsInfo
	}
	return ProductDisplayRedeemable
}

func buildNormalRoute(today string, source LiquiditySource, policy LiquidityPolicy) (*LiquidityRoute, error) {
	route := &LiquidityRoute{Kind: RouteNormal, Status: StatusComplete, AmountBasis: "current_value", ActionRequired: "none"}
	if policy.AccessKind == AccessUnknown {
		route.Status = StatusUnavailable
		route.MissingReasons = []string{"access policy is unknown"}
		route.Assumptions = []LiquidityAssumption{AssumptionUnknownAccess}
		return route, nil
	}
	eligible, assumptions, err := policy.actionEligibleOn(today, false, source.Contract)
	if err != nil {
		route.Status = StatusUnavailable
		route.MissingReasons = []string{"access timing is unknown"}
		route.Assumptions = assumptions
		return route, nil
	}
	route.EligibleOn = &eligible
	route.Assumptions = append(route.Assumptions, assumptions...)
	receipt, receiptAssumptions, err := policy.receiptOn(today, false, source.Contract)
	if err != nil {
		route.Status = StatusPartial
		route.MissingReasons = append(route.MissingReasons, "receipt timing is unknown")
		route.Assumptions = append(route.Assumptions, receiptAssumptions...)
		route.Assumptions = appendUniqueAssumption(route.Assumptions, AssumptionUnknownTiming)
		return route, nil
	}
	route.ReceiptOn = receipt
	route.Assumptions = append(route.Assumptions, receiptAssumptions...)
	gross, basis, err := normalGross(source, policy)
	if err != nil {
		return nil, err
	}
	if gross == nil {
		route.Status = StatusUnavailable
		route.MissingReasons = append(route.MissingReasons, "amount is unknown")
		if source.CurrentNativeValue == nil && source.PriceEvidence == nil {
			route.Assumptions = appendUniqueAssumption(route.Assumptions, AssumptionMissingPrice)
		}
		return route, nil
	}
	route.GrossNative = gross
	route.AmountBasis = basis
	if source.Managed && source.Contract != nil && source.Contract.Kind == ProductTermDeposit {
		route.Assumptions = appendUniqueAssumption(route.Assumptions, AssumptionForecastInterest)
	}
	net, feeUnknown, feeExceeds, err := productReceiptNet(source, basis, *gross, policy.NormalExitFee)
	if err != nil {
		return nil, err
	}
	if feeUnknown {
		route.Status = StatusPartial
		route.MissingReasons = append(route.MissingReasons, "exit fee is unknown")
		route.Assumptions = appendUniqueAssumption(route.Assumptions, AssumptionUnknownFee)
		return route, nil
	}
	route.FeeNative = policy.NormalExitFee
	route.NetNative = net
	if feeExceeds {
		route.Assumptions = appendUniqueAssumption(route.Assumptions, AssumptionFeeExceedsGross)
	}
	if source.Managed {
		route.ActionRequired = "redeem"
	} else if source.Ref.Kind == SourceHolding {
		route.ActionRequired = "sell"
	} else {
		route.ActionRequired = "withdraw"
	}
	return route, nil
}

func normalGross(source LiquiditySource, policy LiquidityPolicy) (*Money, string, error) {
	if source.Managed && source.Contract != nil && source.Contract.Kind == ProductTermDeposit {
		gross, err := source.Contract.ForecastGrossProceeds()
		if err != nil {
			return nil, "", err
		}
		return gross, "principal_plus_unpaid_interest", nil
	}
	if source.CurrentNativeValue == nil {
		return nil, "current_value", nil
	}
	gross := *source.CurrentNativeValue
	return &gross, "current_value", nil
}

func appendUniqueAssumption(values []LiquidityAssumption, next LiquidityAssumption) []LiquidityAssumption {
	for _, existing := range values {
		if existing == next {
			return values
		}
	}
	return append(values, next)
}
