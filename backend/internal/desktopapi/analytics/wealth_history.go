package analytics

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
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
	return current, apierror.Wrap(err)
}

func (s *Service) WealthHistoryOverview(ctx context.Context, request WealthHistoryOverviewRequest) (application.WealthHistoryOverview, error) {
	overview, err := s.app.ReadWealthHistory(ctx, request.Date, request.CompareTo)
	return overview, apierror.Wrap(err)
}

func (s *Service) WealthHistorySeries(ctx context.Context, request WealthHistorySeriesRequest) (application.HistoricalOverviewSeriesResult, error) {
	return s.HistoricalOverviewSeries(ctx, request.From, request.To)
}
