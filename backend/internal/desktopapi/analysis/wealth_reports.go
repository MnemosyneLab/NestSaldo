package analysis

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type WealthReportsListRequest struct {
	WeekStart string `json:"weekStart"`
}

type WealthReportReadRequest struct {
	ID      string `json:"id"`
	Version int    `json:"version"`
}

type WealthReportGenerateRequest struct {
	ID      string `json:"id"`
	Preview *bool  `json:"preview"`
}

func (s *Service) ListWealthReports(ctx context.Context, req WealthReportsListRequest) (application.WealthReportList, error) {
	return s.app.ListWealthReports(ctx, req.WeekStart)
}

func (s *Service) ReadWealthReport(ctx context.Context, req WealthReportReadRequest) (application.WealthReportDetail, error) {
	return s.app.ReadWealthReport(ctx, req.ID, req.Version)
}

func (s *Service) GenerateWealthReport(ctx context.Context, req WealthReportGenerateRequest) (application.WealthReportDetail, error) {
	if req.Preview == nil {
		return application.WealthReportDetail{}, &domain.Error{Code: domain.ErrValidation, Field: "preview", Message: "preview is required"}
	}
	return s.app.GenerateWealthReport(ctx, req.ID, *req.Preview)
}

type WealthReportCompareRequest struct {
	ID          string `json:"id"`
	FromVersion int    `json:"fromVersion"`
	ToVersion   int    `json:"toVersion"`
}

func (s *Service) CompareWealthReports(ctx context.Context, req WealthReportCompareRequest) (application.WealthReportComparison, error) {
	return s.app.CompareWealthReports(ctx, req.ID, req.FromVersion, req.ToVersion)
}
