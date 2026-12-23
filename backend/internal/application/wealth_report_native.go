package application

import (
	"context"
	"errors"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type WealthReportNativeAnalysis struct {
	Currency string               `json:"currency"`
	Analysis WealthReportAnalysis `json:"analysis"`
}

type wealthNativeOptions struct {
	evidence  *snapshotDisplayEvidence
	exchanges []WealthReportExchange
	location  *time.Location
}

// Each currency is its own physical universe. Keep every activity intact:
// the classifier needs both endpoints to distinguish internal movements,
// transfers across the selected boundary and a reversal of an earlier trade.
func buildWealthReportNative(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery, balances WealthReportBalances, scope reportAnalysisScope) ([]WealthReportNativeAnalysis, error) {
	return buildWealthReportNativeWithOptions(ctx, input, query, balances, scope, wealthNativeOptions{})
}

func buildWealthReportNativeWithOptions(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery, balances WealthReportBalances, scope reportAnalysisScope, opts wealthNativeOptions) ([]WealthReportNativeAnalysis, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	out := make([]WealthReportNativeAnalysis, 0, len(balances.Currencies))
	if len(balances.Currencies) == 0 {
		return out, nil
	}
	location := opts.location
	if location == nil && opts.evidence != nil {
		location = opts.evidence.ledgerLocation
	}
	if location == nil {
		var err error
		location, err = displayLedgerLocation(&input.Origin)
		if err != nil {
			return nil, err
		}
	}
	pairs := opts.exchanges
	if pairs == nil {
		var err error
		pairs, err = wealthReportExchangesInLocation(input, query, scope.eligible, location)
		if err != nil {
			return nil, err
		}
	}
	var evidence snapshotDisplayEvidence
	if opts.evidence != nil {
		evidence = *opts.evidence
		evidence.ledgerLocation = location
	} else {
		evidence = reportDisplayEvidence(input, location)
	}
	nativeEvidence := evidence
	nativeEvidence.fx = nil
	nativeEvidence.fxBasis = nil
	for _, series := range balances.Currencies {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		currency := domain.CurrencyCode(series.Currency)
		query.Scope = domain.AnalysisScope{Kind: domain.ScopeCurrency, ID: series.Currency}
		query.Valuation = domain.ValuationNative
		row := WealthReportNativeAnalysis{Currency: series.Currency, Analysis: WealthReportAnalysis{
			Status: domain.CompletenessUnavailable, ReturnStatus: domain.CompletenessUnavailable,
			Drivers: []WealthReportDriver{}, Exchanges: []WealthReportExchange{},
		}}
		if !scope.mismatch[currency] {
			native, err := nativeReportInputs(input, currency, evidence)
			if err != nil {
				return nil, err
			}
			for _, pair := range pairs {
				if pair.Sold.Currency == currency || pair.Bought.Currency == currency {
					row.Analysis.Exchanges = append(row.Analysis.Exchanges, pair)
				}
			}
			if err := row.analyze(ctx, native, query, series.Change.NetWorth, &nativeEvidence); err != nil {
				return nil, err
			}
		}
		out = append(out, row)
	}
	return out, nil
}

// The strict analysis kernel uses item.Complete before reading NativeAmount.
// Re-evaluate that flag on a private copy, using the same native evidence as
// the balance sheet. A missing conversion must not hide a priced holding or
// a cash flow. Unconfirmed prices and missing cash remain incomplete.
func nativeReportInputs(input AnalysisInputs, currency domain.CurrencyCode, evidence snapshotDisplayEvidence) (AnalysisInputs, error) {
	native := input
	native.FXQuotes = nil
	native.Snapshots = make([]domain.DailyValuationSnapshot, 0, len(input.Snapshots))
	for _, day := range input.Snapshots {
		if !day.Complete && len(day.Items) == 0 {
			continue
		}
		items := day.Items
		day.Items, day.MissingCount = nil, 0
		dayEvidence := evidence.forMarketDate(day.LocalDate)
		for _, item := range items {
			if item.NativeCurrency != currency {
				continue
			}
			if !item.Complete || item.QuoteID != nil {
				value, _, err := wealthBalanceLeaf(item, dayEvidence)
				if err != nil {
					return AnalysisInputs{}, err
				}
				item.Complete = value.native.known && !value.native.estimated && fundingGapItemReason(item) == ""
			}
			if item.Complete {
				item.MissingReason = nil
			} else {
				day.MissingCount++
			}
			item.FXQuoteID = nil
			day.Items = append(day.Items, item)
		}
		day.ComponentCount, day.Complete = len(day.Items), day.MissingCount == 0
		native.Snapshots = append(native.Snapshots, day)
	}
	return native, nil
}

func (row *WealthReportNativeAnalysis) analyze(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery, delta WealthReportAmount, evidence *snapshotDisplayEvidence) error {
	// The full component pass also finalizes daily returns over the independent
	// investment subset. Its denomination is necessarily the same here.
	period, err := computeAnalysisForValuationUniverseWithEvidence(ctx, input, query, false, evidence)
	if err != nil {
		var problem *domain.Error
		if errors.As(err, &problem) && problem.Code == domain.ErrValidation && problem.Field == "valuation" {
			// An economic association in a different currency cannot be
			// expressed without FX. Never fall back to the household valuation.
			return nil
		}
		return err
	}
	change := projectWealthReportAnalysis(&row.Analysis, period, period, domain.CurrencyCode(row.Currency))
	if err := row.Analysis.reconcile(change, delta); err != nil {
		return err
	}
	row.Analysis.Activity, err = buildWealthReportActivity(period, input, row.Analysis)
	if err != nil {
		return err
	}
	return row.splitExchangeFlows(period.Days)
}

// Single-currency analysis classifies exchange principal as external flow.
// Split only legs the kernel actually attributed. The independently classified
// fee and the investment return projection are both left untouched.
func (row *WealthReportNativeAnalysis) splitExchangeFlows(days []domain.ComponentDay) error {
	if len(row.Analysis.Exchanges) == 0 {
		return nil
	}
	paired := make(map[string]bool, len(row.Analysis.Exchanges))
	for _, pair := range row.Analysis.Exchanges {
		paired[pair.ActivityID] = true
	}
	var incoming, outgoing, external decimal.Decimal
	for _, day := range days {
		for _, e := range day.AttributedEffects {
			if e.AssetBucket == nil || *e.AssetBucket != domain.BucketExternalFlow ||
				e.SourceEffect.Classification != domain.ClassificationInternalTransfer || !paired[e.SourceEffect.ActivityID.String()] {
				continue
			}
			if e.Amount.Amount().IsPositive() {
				incoming = incoming.Add(e.Amount.Amount())
			} else {
				outgoing = outgoing.Add(e.Amount.Amount())
			}
		}
	}
	if incoming.IsZero() && outgoing.IsZero() {
		return nil
	}
	drivers := make([]WealthReportDriver, 0, len(row.Analysis.Drivers)+3)
	currency := domain.CurrencyCode(row.Currency)
	for _, driver := range row.Analysis.Drivers {
		if driver.Key != string(domain.BucketExternalFlow) {
			drivers = append(drivers, driver)
			continue
		}
		if driver.Money == nil || driver.Money.Currency != currency {
			return &domain.Error{Code: domain.ErrIntegrity, Message: "invalid native flow amount"}
		}
		amount, err := domain.ParseSignedMoney(driver.Money.Amount, currency)
		if err != nil {
			return err
		}
		external = amount.Amount()
	}
	// A net zero external-flow bucket was omitted from the original waterfall.
	// Its non-exchange remainder can still be nonzero.
	for _, flow := range []struct {
		key    string
		amount decimal.Decimal
	}{
		{string(domain.BucketExternalFlow), external.Sub(incoming).Sub(outgoing)},
		{"fx_in", incoming}, {"fx_out", outgoing},
	} {
		if flow.amount.IsZero() {
			continue
		}
		amount, err := domain.NewSignedMoney(flow.amount, currency)
		if err != nil {
			return err
		}
		drivers = append(drivers, WealthReportDriver{Key: flow.key, Money: reportMoney(&amount)})
	}
	row.Analysis.Drivers = drivers
	return nil
}
