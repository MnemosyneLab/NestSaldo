package account

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type GroupedListRequest struct {
	Filter     AccountFilterRequest `json:"filter,omitempty"`
	VisibleIDs []string             `json:"visibleIds"`
}

type InstitutionGroupDTO struct {
	InstitutionID   *string               `json:"institutionId,omitempty"`
	InstitutionName string                `json:"institutionName,omitempty"`
	AccountIDs      []string              `json:"accountIds"`
	ActiveCount     int                   `json:"activeCount"`
	ArchivedCount   int                   `json:"archivedCount"`
	MissingCount    int                   `json:"missingCount"`
	Total           *wire.SignedMoneyView `json:"total,omitempty"`
	KnownSubtotal   *wire.SignedMoneyView `json:"knownSubtotal,omitempty"`
}

type GroupedListDTO struct {
	Rows   []ListRowDTO          `json:"rows"`
	Groups []InstitutionGroupDTO `json:"groups"`
}

func (s *Service) GroupedRows(ctx context.Context, request GroupedListRequest) (GroupedListDTO, error) {
	filter, err := request.Filter.ToDomain()
	if err != nil {
		return GroupedListDTO{}, apierror.Wrap(err)
	}
	if request.VisibleIDs != nil && len(request.VisibleIDs) == 0 {
		return GroupedListDTO{Rows: []ListRowDTO{}, Groups: []InstitutionGroupDTO{}}, nil
	}
	seen := make(map[domain.AccountID]bool, len(request.VisibleIDs))
	for _, rawID := range request.VisibleIDs {
		id, err := domain.ParseAccountID(rawID)
		if err != nil {
			return GroupedListDTO{}, apierror.Wrap(err)
		}
		if !seen[id] {
			seen[id] = true
			filter.AccountIDs = append(filter.AccountIDs, id)
		}
	}
	rows, groups, err := s.app.GroupAccountViews(ctx, filter)
	if err != nil {
		return GroupedListDTO{}, apierror.Wrap(err)
	}
	result := GroupedListDTO{Rows: fromAccountViews(rows), Groups: make([]InstitutionGroupDTO, 0, len(groups))}
	for _, group := range groups {
		entry := InstitutionGroupDTO{
			InstitutionName: group.InstitutionName, AccountIDs: make([]string, 0, len(group.AccountIDs)),
			ActiveCount: group.ActiveCount, ArchivedCount: group.ArchivedCount, MissingCount: group.MissingCount,
			Total: wire.FromSignedMoneyView(group.Total), KnownSubtotal: wire.FromSignedMoneyView(group.KnownSubtotal),
		}
		if group.InstitutionID != nil {
			id := group.InstitutionID.String()
			entry.InstitutionID = &id
		}
		for _, accountID := range group.AccountIDs {
			entry.AccountIDs = append(entry.AccountIDs, accountID.String())
		}
		result.Groups = append(result.Groups, entry)
	}
	return result, nil
}
