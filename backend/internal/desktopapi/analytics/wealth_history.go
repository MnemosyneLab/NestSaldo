package analytics

import (
	"cmp"
	"context"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type WealthHistoryOverviewRequest struct {
	Date      string `json:"date"`
	CompareTo string `json:"compareTo"`
}

type WealthHistorySeriesRequest struct {
	From string `json:"from"`
	To   string `json:"to"`
}

type wealthHistoryAccountIcon struct {
	Key                 string `json:"key"`
	UsesTypeIcon        bool   `json:"usesTypeIcon,omitempty"`
	AccountType         string `json:"accountType"`
	InstitutionID       string `json:"institutionId,omitempty"`
	InstitutionIconType string `json:"institutionIconType,omitempty"`
}

type WealthHistoryContextDTO struct {
	application.WealthHistoryCalendar
	AccountIcons map[string]wealthHistoryAccountIcon `json:"accountIcons"`
}

func (s *Service) WealthHistoryContext(ctx context.Context) (WealthHistoryContextDTO, error) {
	calendar, err := s.app.WealthHistoryCalendar(ctx)
	if err != nil {
		return WealthHistoryContextDTO{}, apierror.Wrap(err)
	}
	accounts, err := s.app.ListAccounts(ctx, domain.AccountFilter{IncludeArchived: true})
	if err != nil {
		return WealthHistoryContextDTO{}, apierror.Wrap(err)
	}
	icons := make(map[string]wealthHistoryAccountIcon, len(accounts))
	for _, record := range accounts {
		account := record.Account
		key, usesTypeIcon := wire.AccountDisplayIcon(account, record.InstitutionIconKey)
		icon := wealthHistoryAccountIcon{
			Key:                 key,
			UsesTypeIcon:        usesTypeIcon,
			AccountType:         string(account.AccountType),
			InstitutionIconType: wire.InheritedInstitutionIconType(account, record.InstitutionIconType),
		}
		if account.InstitutionID != nil {
			icon.InstitutionID = account.InstitutionID.String()
		}
		icons[account.ID.String()] = icon
	}
	return WealthHistoryContextDTO{WealthHistoryCalendar: calendar, AccountIcons: icons}, nil
}

func (s *Service) WealthHistoryCurrent(ctx context.Context) (application.HistoricalOverviewResult, error) {
	current, err := s.app.CurrentWealthHistory(ctx)
	if err == nil {
		orderWealthHistoryLists(&current)
	}
	return current, apierror.Wrap(err)
}

func (s *Service) WealthHistoryOverview(ctx context.Context, request WealthHistoryOverviewRequest) (application.WealthHistoryOverview, error) {
	overview, err := s.app.ReadWealthHistory(ctx, request.Date, request.CompareTo)
	if err == nil {
		orderWealthHistoryLists(&overview.HistoricalOverviewResult)
	}
	return overview, apierror.Wrap(err)
}

func orderWealthHistoryLists(overview *application.HistoricalOverviewResult) {
	orderWealthHistoryAccounts(overview.Rows, overview.Right != nil)
	if overview.Right == nil {
		for _, allocations := range [][]application.HistoricalOverviewAllocation{overview.Left.ByClass, overview.Left.ByCurrency} {
			slices.SortStableFunc(allocations, func(a, b application.HistoricalOverviewAllocation) int {
				return compareWealthAmounts(wealthAmount(a.Amount), wealthAmount(b.Amount))
			})
		}
		return
	}
	categoryAmount := func(cell application.HistoricalCategoryCell) *decimal.Decimal {
		if cell.Amount != nil {
			return wealthAmount(*cell.Amount)
		}
		if cell.KnownAmount != nil {
			return wealthAmount(*cell.KnownAmount)
		}
		return nil
	}
	slices.SortStableFunc(overview.Categories, func(a, b application.HistoricalCategoryComparison) int {
		if group := cmp.Or(cmp.Compare(a.Role, b.Role), cmp.Compare(a.Dimension, b.Dimension)); group != 0 {
			return group
		}
		return compareWealthAmounts(categoryAmount(a.Right), categoryAmount(b.Right))
	})
}

func orderWealthHistoryAccounts(rows []application.HistoricalOverviewRow, compare bool) {
	amounts := make(map[string]*decimal.Decimal, len(rows))
	indices := make(map[string]int, len(rows))
	for index, row := range rows {
		cell := row.Left
		if compare {
			cell = row.Right
		}
		amount := wealthHistoryCellAmount(cell)
		if amount != nil && row.Role == "liability" {
			signed := amount.Neg()
			amount = &signed
		}
		amounts[row.Key] = amount
		indices[row.Key] = index
	}
	parentKey := func(row application.HistoricalOverviewRow) string {
		if row.ParentKey == "" {
			return row.Key
		}
		return row.ParentKey
	}
	slices.SortStableFunc(rows, func(a, b application.HistoricalOverviewRow) int {
		parentA, parentB := parentKey(a), parentKey(b)
		// Keep each account and its expanded rows together.
		if parentA != parentB {
			return cmp.Or(compareWealthAmounts(amounts[parentA], amounts[parentB]),
				cmp.Compare(indices[parentA], indices[parentB]), cmp.Compare(parentA, parentB))
		}
		if a.ParentKey == "" || b.ParentKey == "" {
			return cmp.Compare(indices[a.Key], indices[b.Key])
		}
		return compareWealthAmounts(amounts[a.Key], amounts[b.Key])
	})
}

func wealthHistoryCellAmount(cell *application.HistoricalOverviewCell) *decimal.Decimal {
	if cell == nil {
		return nil
	}
	if total := cell.DisplayValuation.Total; total != nil {
		if cell.BaseAmount != nil {
			return wealthAmount(*cell.BaseAmount)
		}
		return wealthAmount(total.Amount)
	}
	if subtotal := cell.DisplayValuation.KnownSubtotal; subtotal != nil {
		return wealthAmount(subtotal.Amount)
	}
	return nil
}

func wealthAmount(exact string) *decimal.Decimal {
	amount, err := decimal.NewFromString(exact)
	if err != nil {
		return nil
	}
	return &amount
}

func compareWealthAmounts(a, b *decimal.Decimal) int {
	switch {
	case a != nil && b != nil:
		return b.Cmp(*a)
	case a != nil:
		return -1
	case b != nil:
		return 1
	default:
		return 0
	}
}

func (s *Service) WealthHistorySeries(ctx context.Context, request WealthHistorySeriesRequest) (application.HistoricalOverviewSeriesResult, error) {
	return s.HistoricalOverviewSeries(ctx, request.From, request.To)
}
