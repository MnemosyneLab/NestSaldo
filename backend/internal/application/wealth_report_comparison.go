package application

import (
	"cmp"
	"context"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type WealthReportComparison struct {
	FromVersion int                            `json:"fromVersion"`
	ToVersion   int                            `json:"toVersion"`
	Household   WealthReportSeriesComparison   `json:"household"`
	Currencies  []WealthReportSeriesComparison `json:"currencies"`
}

type WealthReportSeriesComparison struct {
	AnalysisChanges []WealthReportComparisonMetric `json:"analysisChanges,omitempty"`
	Currency        string                         `json:"currency"`
	Opening         WealthReportAmountComparison   `json:"opening"`
	Closing         WealthReportAmountComparison   `json:"closing"`
	Change          WealthReportAmountComparison   `json:"change"`
	FromGrowthRate  *string                        `json:"fromGrowthRate,omitempty"`
	ToGrowthRate    *string                        `json:"toGrowthRate,omitempty"`
}

// A nil side denotes an absent currency series. An existing series with a
// gap retains its amount and quality, even when the amount itself is unknown.
type WealthReportAmountComparison struct {
	Before *WealthReportAmount `json:"before,omitempty"`
	After  *WealthReportAmount `json:"after,omitempty"`
	Delta  *string             `json:"delta,omitempty"`
	Status string              `json:"status"`
}

// CompareWealthReports reads two archived versions under one shared permit.
// A zero target selects the latest version once. No current ledger values are
// projected onto either report.
func (s *Service) CompareWealthReports(ctx context.Context, id string, fromVersion, toVersion int) (result WealthReportComparison, err error) {
	if fromVersion <= 0 || toVersion < 0 {
		return result, &domain.Error{Code: domain.ErrValidation, Field: "version", Message: "invalid report comparison versions"}
	}
	err = s.WithRead(ctx, func(ctx context.Context) error {
		from, err := s.ReadWealthReport(ctx, id, fromVersion)
		if err != nil {
			return err
		}
		to, err := s.ReadWealthReport(ctx, id, toVersion)
		if err != nil {
			return err
		}
		if from.Version != fromVersion || to.Version <= 0 || (toVersion != 0 && to.Version != toVersion) {
			return &domain.Error{Code: domain.ErrIntegrity, Field: "version", Message: "unexpected archived report version"}
		}
		result, err = compareWealthReportVersions(from, to)
		return err
	})
	return result, err
}

// Policies 3 through 7 extend the analysis without changing policy 2's net-worth
// measurements. This exception applies only to balance comparisons.
func reportBalancePolicy(policy string) string {
	switch policy {
	case "household-closed-days/3", "household-closed-days/4", "household-closed-days/5", "household-closed-days/6", "household-closed-days/7":
		return "household-closed-days/2"
	}
	return policy
}

func compareWealthReportVersions(from, to WealthReportDetail) (WealthReportComparison, error) {
	compatible := reportBalancePolicy(from.Policy) == reportBalancePolicy(to.Policy) && from.Timezone == to.Timezone && from.Period == to.Period
	household, err := compareWealthSeries(&from.Balances.Household, &to.Balances.Household, compatible)
	if err != nil {
		return WealthReportComparison{}, err
	}
	// A new analysis policy may change the meaning of a cash flow even when
	// the balance policy is compatible. Compare only like-for-like archives.
	compareAnalysis := compatible && from.Policy == to.Policy
	if compareAnalysis && from.Balances.Household.Currency == to.Balances.Household.Currency {
		household.AnalysisChanges, err = compareArchivedAnalysis(from.Analysis, to.Analysis, household.Currency)
		if err != nil {
			return WealthReportComparison{}, err
		}
	}
	// Pair by native denomination even when only one version held it.
	type pair struct{ before, after *WealthReportSeries }
	pairs := make(map[string]pair)
	for i := range from.Balances.Currencies {
		row := &from.Balances.Currencies[i]
		if pairs[row.Currency].before != nil {
			return WealthReportComparison{}, &domain.Error{Code: domain.ErrIntegrity, Field: "currency", Message: "duplicate report currency"}
		}
		pairs[row.Currency] = pair{before: row}
	}
	for i := range to.Balances.Currencies {
		row := &to.Balances.Currencies[i]
		p := pairs[row.Currency]
		if p.after != nil {
			return WealthReportComparison{}, &domain.Error{Code: domain.ErrIntegrity, Field: "currency", Message: "duplicate report currency"}
		}
		p.after = row
		pairs[row.Currency] = p
	}
	out := WealthReportComparison{
		FromVersion: from.Version, ToVersion: to.Version, Household: household,
		Currencies: make([]WealthReportSeriesComparison, 0, len(pairs)),
	}
	for _, p := range pairs {
		currency, err := compareWealthSeries(p.before, p.after, compatible)
		if err != nil {
			return WealthReportComparison{}, err
		}
		if compareAnalysis && p.before != nil && p.after != nil {
			before, after := nativeAnalysisFor(from.NativeAnalysis, currency.Currency), nativeAnalysisFor(to.NativeAnalysis, currency.Currency)
			if before != nil && after != nil {
				currency.AnalysisChanges, err = compareArchivedAnalysis(*before, *after, currency.Currency)
				if err != nil {
					return WealthReportComparison{}, err
				}
			}
		}
		out.Currencies = append(out.Currencies, currency)
	}
	slices.SortFunc(out.Currencies, func(a, b WealthReportSeriesComparison) int {
		if a.Currency == household.Currency && b.Currency != household.Currency {
			return -1
		}
		if b.Currency == household.Currency && a.Currency != household.Currency {
			return 1
		}
		return cmp.Compare(a.Currency, b.Currency)
	})
	return out, nil
}

func compareWealthSeries(from, to *WealthReportSeries, compatible bool) (WealthReportSeriesComparison, error) {
	var out WealthReportSeriesComparison
	// Copy the three small amounts so the result does not retain annual
	// source and trend arrays through pointers into the archived reports.
	if from != nil {
		out.Currency, out.FromGrowthRate = from.Currency, from.GrowthRate
		out.Opening.Before = new(from.Opening.NetWorth)
		out.Closing.Before = new(from.Closing.NetWorth)
		out.Change.Before = new(from.Change.NetWorth)
	}
	if to != nil {
		out.Currency, out.ToGrowthRate = to.Currency, to.GrowthRate
		out.Opening.After = new(to.Opening.NetWorth)
		out.Closing.After = new(to.Closing.NetWorth)
		out.Change.After = new(to.Change.NetWorth)
	}
	if from != nil && to != nil {
		compatible = compatible && from.Currency == to.Currency && from.Opening.Date == to.Opening.Date && from.Closing.Date == to.Closing.Date
	}
	for _, item := range []*WealthReportAmountComparison{&out.Opening, &out.Closing, &out.Change} {
		if (from != nil && item.Before.Currency != from.Currency) || (to != nil && item.After.Currency != to.Currency) {
			return WealthReportSeriesComparison{}, &domain.Error{Code: domain.ErrIntegrity, Field: "currency", Message: "inconsistent archived report currency"}
		}
		if err := item.compare(compatible); err != nil {
			return WealthReportSeriesComparison{}, err
		}
	}
	return out, nil
}

func (item *WealthReportAmountComparison) compare(compatible bool) error {
	before, after := item.Before, item.After
	const complete = string(domain.CompletenessOK)
	switch {
	case before == nil:
		item.Status = "added"
	case after == nil:
		item.Status = "removed"
	case !compatible:
		item.Status = "incompatible"
	case after.Status == complete && !after.Estimated && (before.Status != complete || before.Estimated):
		item.Status = "resolved"
	case before.Status != complete || after.Status != complete:
		item.Status = "incomplete"
	case before.Estimated || after.Estimated:
		item.Status = "estimated"
	default:
		currency := domain.CurrencyCode(after.Currency)
		a, errA := domain.ParseSignedMoney(before.Amount, currency)
		b, errB := domain.ParseSignedMoney(after.Amount, currency)
		if errA != nil || errB != nil {
			return &domain.Error{Code: domain.ErrIntegrity, Field: "amount", Message: "invalid archived report amount"}
		}
		delta, err := domain.NewSignedMoney(b.Amount().Sub(a.Amount()), currency)
		if err != nil {
			return err
		}
		item.Status, item.Delta = "comparable", new(delta.CanonicalAmount())
	}
	return nil
}

func nativeAnalysisFor(rows []WealthReportNativeAnalysis, currency string) *WealthReportAnalysis {
	for i := range rows {
		if rows[i].Currency == currency {
			return &rows[i].Analysis
		}
	}
	return nil
}

// Reuse period comparison eligibility. Unknown figures stay absent, including
// for an incomplete attribution. A missing driver is zero only when the entire
// waterfall on that side was reconciled.
func compareArchivedAnalysis(from, to WealthReportAnalysis, currency string) ([]WealthReportComparisonMetric, error) {
	keys := []string{"income", "expenses", "savings", "savingsRate", "investmentReturn", "returnRate"}
	before, after := periodMetrics(WealthReportSeries{}, from), periodMetrics(WealthReportSeries{}, to)
	drivers := []string{}
	for _, side := range []struct {
		analysis WealthReportAnalysis
		values   reportMetrics
	}{{from, before}, {to, after}} {
		analysis, values := side.analysis, side.values
		for _, m := range []*domain.MoneyView{analysis.Income, analysis.Expenses, analysis.Savings, analysis.InvestmentReturn} {
			if m != nil && string(m.Currency) != currency {
				return nil, &domain.Error{Code: domain.ErrIntegrity, Field: "currency", Message: "inconsistent analysis currency"}
			}
		}
		if before["savings"] == "" || after["savings"] == "" {
			continue
		}
		for _, row := range analysis.Drivers {
			if row.Key == "income" || row.Key == "spending" {
				continue
			}
			key := "driver." + row.Key
			if row.Money == nil {
				// A present but unavailable amount is distinct from a missing bucket.
				values[key] = ""
				continue
			}
			if string(row.Money.Currency) != currency {
				return nil, &domain.Error{Code: domain.ErrIntegrity, Field: "currency", Message: "inconsistent driver currency"}
			}
			if !slices.Contains(drivers, key) {
				drivers = append(drivers, key)
			}
			values[key] = row.Money.Amount
		}
	}
	for _, key := range drivers {
		if _, exists := before[key]; !exists {
			before[key] = "0"
		}
		if _, exists := after[key]; !exists {
			after[key] = "0"
		}
	}
	rows, err := compareReportMetrics(after, before, true, append(keys, drivers...))
	if err != nil {
		return nil, err
	}
	return slices.DeleteFunc(rows, func(row WealthReportComparisonMetric) bool {
		return row.Delta != nil && *row.Delta == "0"
	}), nil
}
