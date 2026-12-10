package main

/*
#include "NestSaldoAccounts.h"
*/
import "C"

import (
	"context"
	"errors"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/liquidity"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/reconciliation"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

type accountToolsKey struct {
	ID string `json:"id"`
}

type accountReconciliationSummary struct {
	Sessions []domain.ReconciliationSession `json:"sessions"`
	Last     *domain.ReconciliationSession  `json:"last"`
}

func readAccountReconciliation(ctx context.Context, service *reconciliation.Service, request accountToolsKey) (any, error) {
	account, err := domain.ParseAccountID(request.ID)
	if err != nil {
		return nil, err
	}
	sessions, err := service.List(ctx)
	if err != nil {
		return nil, err
	}
	last, err := service.LastSuccess(ctx, account.String())
	if err != nil {
		return nil, err
	}
	result := accountReconciliationSummary{Sessions: make([]domain.ReconciliationSession, 0), Last: last}
	for _, session := range sessions {
		if slices.Contains(session.AccountIDs, account.String()) || slices.ContainsFunc(session.Accounts,
			func(candidate domain.ReconciliationAccount) bool { return candidate.AccountID == account.String() }) {
			result.Sessions = append(result.Sessions, session)
		}
	}
	return result, nil
}

func accountToolRequest[T any, R any](ctx context.Context, payload C.nestsaldo_text, action func(context.Context, T) (R, error)) (any, error) {
	var request T
	if err := readJSONRequest(payload, &request); err != nil {
		return nil, err
	}
	return action(ctx, request)
}

func accountToolByID[R any](ctx context.Context, payload C.nestsaldo_text, action func(context.Context, string) (R, error)) (any, error) {
	return accountToolRequest(ctx, payload, func(ctx context.Context, request accountToolsKey) (R, error) {
		return action(ctx, request.ID)
	})
}

type reconciliationHistory struct {
	Links               []domain.ReconciliationLinkedChange    `json:"links"`
	Changes             []domain.ReconciliationFinancialChange `json:"changes"`
	Activities          map[string]wire.ActivityDTO            `json:"activities"`
	ProductActivities   map[string]string                      `json:"productActivities"`
	OperationProductIDs map[string][]string                    `json:"operationProductIds,omitempty"`
}

type reconciliationProductResult struct {
	Receipt struct {
		ActivityIDs []string `json:"activityIds"`
		ProductIDs  []string `json:"productIds"`
	} `json:"receipt"`
}

func readReconciliationHistory(ctx context.Context, s *managementSession, id string) (reconciliationHistory, error) {
	links, err := s.reconciliation.Links(ctx, id)
	if err != nil {
		return reconciliationHistory{}, err
	}
	changes, err := s.reconciliation.Changes(ctx, id, "")
	if err != nil {
		return reconciliationHistory{}, err
	}

	ids := make(map[string]struct{})
	products := make(map[string]string)
	operationProducts := make(map[string][]string)
	addProduct := func(id string, result reconciliationProductResult) {
		if len(result.Receipt.ProductIDs) != 0 {
			operationProducts[id] = result.Receipt.ProductIDs
		}
		if activityIDs := result.Receipt.ActivityIDs; len(activityIDs) == 1 && activityIDs[0] != "" {
			products[id] = activityIDs[0]
			ids[activityIDs[0]] = struct{}{}
		}
	}
	for _, link := range links {
		switch link.Family {
		case "activity":
			ids[link.OperationID] = struct{}{}
		case "product_operation":
			var evidence struct {
				Committed struct {
					Result reconciliationProductResult `json:"result"`
				} `json:"committed"`
			}
			if jsoncodec.Unmarshal(link.Evidence, &evidence) == nil {
				addProduct(link.OperationID, evidence.Committed.Result)
			}
		}
	}
	for _, change := range changes {
		var evidence struct {
			ActivityID string                      `json:"activityId"`
			Result     reconciliationProductResult `json:"result"`
		}
		if jsoncodec.Unmarshal(change.Evidence, &evidence) != nil {
			continue
		}
		if evidence.ActivityID != "" {
			ids[evidence.ActivityID] = struct{}{}
		}
		if change.Family == "product_operation" {
			addProduct(change.FactID, evidence.Result)
		}
	}
	activities := make(map[string]wire.ActivityDTO, len(ids))
	for id := range ids {
		activity, err := s.ledger.Activity(ctx, id)
		if err != nil {
			var problem *apierror.WireError
			if errors.As(err, &problem) && problem.Code == string(domain.ErrNotFound) {
				continue
			}
			return reconciliationHistory{}, err
		}
		activities[id] = activity
	}
	return reconciliationHistory{Links: links, Changes: changes, Activities: activities, ProductActivities: products, OperationProductIDs: operationProducts}, nil
}

//export nestsaldo_account_reconciliation
func nestsaldo_account_reconciliation(handle C.uint64_t, operation, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		verb, err := readText(operation, 32, "operation")
		if err != nil {
			return nil, err
		}
		return withManagement(handle, func(s *managementSession) (any, error) {
			ctx := context.Background()
			service := s.reconciliation
			switch verb {
			case "list":
				return accountToolRequest(ctx, payload, func(ctx context.Context, input accountToolsKey) (any, error) {
					return readAccountReconciliation(ctx, service, input)
				})
			case "list_all":
				return service.List(ctx)
			case "account_choices":
				return accountToolRequest(ctx, payload, service.AccountChoices)
			case "detail":
				return accountToolByID(ctx, payload, service.Get)
			case "workbench":
				return accountToolByID(ctx, payload, service.Workbench)
			case "history":
				return accountToolByID(ctx, payload, func(ctx context.Context, id string) (reconciliationHistory, error) {
					return readReconciliationHistory(ctx, s, id)
				})
			case "links":
				return accountToolByID(ctx, payload, service.Links)
			case "changes":
				return accountToolRequest(ctx, payload, func(ctx context.Context, input struct {
					ID        string `json:"id"`
					AccountID string `json:"accountId"`
				}) ([]domain.ReconciliationFinancialChange, error) {
					return service.Changes(ctx, input.ID, input.AccountID)
				})
			case "preview":
				return accountToolRequest(ctx, payload, service.Preview)
			case "confirm":
				return accountToolByID(ctx, payload, service.Commit)
			case "preview_adjustment":
				return accountToolRequest(ctx, payload, service.PreviewAdjustment)
			case "confirm_adjustment":
				return accountToolByID(ctx, payload, service.CommitAdjustment)
			default:
				return nil, failure("validation", "operation", "unsupported reconciliation operation")
			}
		})
	})
}

type accountValuationReview struct {
	Preview liquidity.ProductValuationPreviewDTO `json:"preview"`
	Token   string                               `json:"token"`
}

type accountValuationConfirmation struct {
	Command           application.ProductValuationCommand `json:"command"`
	MutationID        string                              `json:"mutationId"`
	ReviewedStateHash string                              `json:"reviewedStateHash"`
	Token             string                              `json:"token"`
}

//export nestsaldo_account_products
func nestsaldo_account_products(handle C.uint64_t, operation, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		verb, err := readText(operation, 32, "operation")
		if err != nil {
			return nil, err
		}
		return withManagement(handle, func(s *managementSession) (any, error) {
			ctx := context.Background()
			service := liquidity.NewService(s.app)
			switch verb {
			case "list":
				return accountToolRequest(ctx, payload, service.ListProducts)
			case "detail":
				return accountToolByID(ctx, payload, service.Product)
			case "operations":
				return accountToolRequest(ctx, payload, service.ListOperations)
			case "preview":
				return accountToolRequest(ctx, payload, service.PreviewProductOperation)
			case "confirm":
				return accountToolRequest(ctx, payload, service.RecordProductOperation)
			case "update_terms":
				return accountToolRequest(ctx, payload, service.UpdateProductTerms)
			case "preview_valuation":
				return accountToolRequest(ctx, payload, func(ctx context.Context, input application.ProductValuationCommand) (accountValuationReview, error) {
					result, token, err := service.PreviewProductValuation(ctx, input)
					return accountValuationReview{Preview: result, Token: token}, err
				})
			case "confirm_valuation":
				return accountToolRequest(ctx, payload, func(ctx context.Context, input accountValuationConfirmation) (liquidity.ProductValuationReceiptDTO, error) {
					return service.CommitProductValuation(ctx, input.Command, input.MutationID, input.ReviewedStateHash, input.Token)
				})
			default:
				return nil, failure("validation", "operation", "unsupported account product operation")
			}
		})
	})
}
