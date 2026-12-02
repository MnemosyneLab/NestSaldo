package liquidity

import (
	"context"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type Service struct {
	app *application.Service
}

func NewService(app *application.Service) *Service {
	return &Service{app: app}
}

func (s *Service) Product(ctx context.Context, productID string) (ProductDetailDTO, error) {
	id, err := domain.ParseProductContractID(strings.TrimSpace(productID))
	if err != nil {
		return ProductDetailDTO{}, apierror.Wrap(err)
	}
	detail, err := s.app.Product(ctx, id)
	if err != nil {
		return ProductDetailDTO{}, apierror.Wrap(err)
	}
	return fromProductDetail(detail), nil
}

func (s *Service) ListProducts(ctx context.Context, request ListProductsRequest) ([]ProductDetailDTO, error) {
	var accountID *domain.AccountID
	if request.AccountID != nil && strings.TrimSpace(*request.AccountID) != "" {
		parsed, err := domain.ParseAccountID(*request.AccountID)
		if err != nil {
			return nil, apierror.Wrap(err)
		}
		accountID = &parsed
	}
	details, err := s.app.ListProducts(ctx, accountID, request.IncludeClosed)
	if err != nil {
		return nil, apierror.Wrap(err)
	}
	result := make([]ProductDetailDTO, 0, len(details))
	for _, detail := range details {
		result = append(result, fromProductDetail(detail))
	}
	return result, nil
}

func (s *Service) ListOperations(ctx context.Context, request ListOperationsRequest) (ProductOperationPageDTO, error) {
	productID, err := domain.ParseProductContractID(strings.TrimSpace(request.ProductID))
	if err != nil {
		return ProductOperationPageDTO{}, apierror.Wrap(err)
	}
	page, err := s.app.ListProductOperations(ctx, productID, request.Cursor, request.Limit)
	if err != nil {
		return ProductOperationPageDTO{}, apierror.Wrap(err)
	}
	dto := ProductOperationPageDTO{Operations: make([]ProductOperationDTO, 0, len(page.Operations)), Next: page.Next}
	if page.LatestRecordedOperationID != nil {
		id := page.LatestRecordedOperationID.String()
		dto.LatestRecordedOperationID = &id
	}
	dto.Undo = ProductUndoAvailabilityDTO{Allowed: page.Undo.Allowed, Reason: page.Undo.Reason}
	if target := page.Undo.Operation; target != nil {
		dto.Undo.Operation = &ProductUndoOperationDTO{ID: target.ID.String(), Kind: string(target.Kind), EffectiveAt: wire.FormatTime(target.EffectiveAt), CreatedAt: wire.FormatTime(target.CreatedAt)}
	}

	for _, operation := range page.Operations {
		row := fromOperation(operation.ProductOperation)
		if operation.ReversedByOperationID != nil {
			id := operation.ReversedByOperationID.String()
			row.ReversedByOperationID = &id
		}
		dto.Operations = append(dto.Operations, row)
	}
	return dto, nil
}

func (s *Service) UpdateProductTerms(ctx context.Context, request UpdateProductTermsRequest) (ProductDetailDTO, error) {
	if request.ReconciliationLink != nil {
		return ProductDetailDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrValidation, Field: "reconciliationLink", Message: "linked terms require the reconciliation preview and commit workflow"})
	}
	productID, err := domain.ParseProductContractID(strings.TrimSpace(request.ProductID))
	if err != nil {
		return ProductDetailDTO{}, apierror.Wrap(err)
	}
	detail, err := s.app.UpdateProductTerms(ctx, application.UpdateProductTermsInput{
		ProductID: productID, ExpectedRevision: request.ExpectedRevision, Terms: request.Terms, Policy: request.Policy,
	})
	if err != nil {
		return ProductDetailDTO{}, apierror.Wrap(err)
	}
	return fromProductDetail(detail), nil
}

func (s *Service) PreviewProductValuation(ctx context.Context, command application.ProductValuationCommand) (ProductValuationPreviewDTO, string, error) {
	preview, token, err := s.app.PreviewProductValuationGuarded(ctx, command)
	if err != nil {
		return ProductValuationPreviewDTO{}, "", apierror.Wrap(err)
	}
	return FromProductValuationPreview(preview), token, nil
}

func (s *Service) CommitProductValuation(ctx context.Context, command application.ProductValuationCommand, mutationID, reviewedStateHash, previewToken string) (ProductValuationReceiptDTO, error) {
	receipt, err := s.app.CommitProductValuationGuarded(ctx, command, mutationID, reviewedStateHash, previewToken)
	if err != nil {
		return ProductValuationReceiptDTO{}, apierror.Wrap(err)
	}
	return FromProductValuationReceipt(receipt), nil
}

func (s *Service) PreviewProductOperation(ctx context.Context, request ProductCommandRequest) (ProductOperationPreviewDTO, error) {
	command, err := request.toApplication()
	if err != nil {
		return ProductOperationPreviewDTO{}, apierror.Wrap(err)
	}
	preview, err := s.app.PreviewProductOperation(ctx, command)
	if err != nil {
		return ProductOperationPreviewDTO{}, apierror.Wrap(err)
	}
	return fromPreview(preview), nil
}

func (s *Service) RecordProductOperation(ctx context.Context, request RecordProductOperationRequest) (ProductOperationReceiptDTO, error) {
	command, err := request.Command.toApplication()
	if err != nil {
		return ProductOperationReceiptDTO{}, apierror.Wrap(err)
	}
	receipt, err := s.app.RecordProductOperation(ctx, command, request.MutationID, request.ReviewedStateHash)
	if err != nil {
		return ProductOperationReceiptDTO{}, apierror.Wrap(err)
	}
	return fromReceipt(receipt), nil
}
