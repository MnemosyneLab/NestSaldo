package application

import (
	"cmp"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// WealthConcentration uses the selected day's historical leaves. Parent
// account summaries and the comparison side never contribute to the partition.
type WealthConcentration struct {
	Positive         string                     `json:"positive"`
	Negative         string                     `json:"negative"`
	ZeroCount        int                        `json:"zeroCount"`
	MissingCount     int                        `json:"missingCount"`
	ProvisionalCount int                        `json:"provisionalCount"`
	Classes          []WealthConcentrationGroup `json:"classes"`
	Assets           []WealthConcentrationGroup `json:"assets"`
	Leaves           []WealthConcentrationLeaf  `json:"leaves"`
}

type WealthConcentrationGroup struct {
	ID               string   `json:"id"`
	AssetClass       string   `json:"assetClass"`
	Label            string   `json:"label"`
	Amount           string   `json:"amount"`
	Ratio            string   `json:"ratio"`
	LeafIDs          []string `json:"leafIds"`
	MissingCount     int      `json:"missingCount"`
	ProvisionalCount int      `json:"provisionalCount"`
	positive         decimal.Decimal
}

type WealthConcentrationLeaf struct {
	ID          string  `json:"id"`
	AssetClass  string  `json:"assetClass"`
	Kind        string  `json:"kind"`
	Label       string  `json:"label"`
	Account     string  `json:"account"`
	Currency    string  `json:"currency"`
	Amount      *string `json:"amount"`
	Ratio       string  `json:"ratio,omitempty"`
	Provisional bool    `json:"provisional"`
	Unresolved  bool    `json:"unresolved"`
}

func projectWealthConcentration(rows []HistoricalOverviewRow) (*WealthConcentration, error) {
	if rows == nil {
		return nil, nil
	}
	result := &WealthConcentration{Leaves: []WealthConcentrationLeaf{}}
	classes := map[string]*WealthConcentrationGroup{}
	assets := map[string]*WealthConcentrationGroup{}
	accounts := make(map[string]string)
	for _, row := range rows {
		if row.Kind == "account" && row.Left != nil {
			accounts[row.AccountID] = row.Name
		}
	}
	positive, negative := decimal.Zero, decimal.Zero
	for _, row := range rows {
		cell := row.Left
		if row.ParentKey == "" || cell == nil || !cell.Included {
			continue
		}
		if historicalCellRole(row, cell) != string(domain.RoleAsset) {
			continue
		}
		if cell.Complete && cell.BaseAmount != nil && *cell.BaseAmount == "0" {
			continue
		}
		class := cell.AssetClass
		if class == "" {
			class = domain.BucketOtherAsset
		}
		leaf := WealthConcentrationLeaf{ID: row.Key, AssetClass: class, Kind: row.Kind, Label: row.Name,
			Account: accounts[row.AccountID], Currency: cell.Currency, Amount: cell.BaseAmount,
			Unresolved: cell.BaseAmount == nil || (!cell.Complete && cell.DisplayValuation.Total == nil)}
		amount := decimal.Zero
		if leaf.Unresolved {
			result.MissingCount++
			leaf.Amount = nil
		} else {
			var err error
			amount, err = decimal.NewFromString(*cell.BaseAmount)
			if err != nil {
				return nil, err
			}
			amount = historicalCellMagnitude(row, cell, amount)
			leaf.Amount = historicalString(amount.String())
			leaf.Provisional = cell.DisplayValuation.Quality.Coverage != domain.CoverageVerified
			if leaf.Provisional {
				result.ProvisionalCount++
			}
			switch amount.Sign() {
			case 1:
				positive = positive.Add(amount)
			case -1:
				negative = negative.Add(amount)
			}
		}
		assetID := row.Key
		if row.InstrumentID != "" {
			assetID = "instrument:" + row.InstrumentID
		}
		addConcentrationLeaf(classes, "class:"+class, class, class, leaf, amount)
		addConcentrationLeaf(assets, assetID, class, row.Name, leaf, amount)
		result.Leaves = append(result.Leaves, leaf)
	}
	result.Positive, result.Negative = positive.String(), negative.String()
	result.Classes = finishConcentrationGroups(classes, positive)
	result.Assets = finishConcentrationGroups(assets, positive)
	if positive.IsPositive() {
		for i := range result.Leaves {
			leaf := &result.Leaves[i]
			if leaf.Amount != nil {
				amount, _ := decimal.NewFromString(*leaf.Amount)
				if !amount.IsNegative() {
					leaf.Ratio = amount.Div(positive).String()
				}
			}
		}
	}
	return result, nil
}

func addConcentrationLeaf(groups map[string]*WealthConcentrationGroup, id, class, label string, leaf WealthConcentrationLeaf, value decimal.Decimal) {
	group := groups[id]
	if group == nil {
		group = &WealthConcentrationGroup{ID: id, AssetClass: class, Label: label}
		groups[id] = group
	}
	group.LeafIDs = append(group.LeafIDs, leaf.ID)
	if value.IsPositive() {
		group.positive = group.positive.Add(value)
	}
	if leaf.Unresolved {
		group.MissingCount++
	}
	if leaf.Provisional {
		group.ProvisionalCount++
	}
}

func finishConcentrationGroups(groups map[string]*WealthConcentrationGroup, total decimal.Decimal) []WealthConcentrationGroup {
	out := make([]WealthConcentrationGroup, 0, len(groups))
	for _, group := range groups {
		group.Amount = group.positive.String()
		if total.IsPositive() {
			group.Ratio = group.positive.Div(total).String()
		}
		out = append(out, *group)
	}
	slices.SortFunc(out, func(a, b WealthConcentrationGroup) int {
		return cmp.Or(b.positive.Cmp(a.positive), cmp.Compare(a.ID, b.ID))
	})
	return out
}
