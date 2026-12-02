package maintenance

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/marketdata"
)

func (s *Service) ReviewSync(ctx context.Context, request marketdata.SyncRequestDTO) (marketdata.SyncPlanPreviewDTO, error) {
	result, err := s.app.ReviewMarketDataSync(ctx, request.ApplicationRequest())
	return marketdata.SyncPreviewDTO(result), apierror.Wrap(err)
}

type ConfirmSyncRequest struct {
	Request  marketdata.SyncRequestDTO `json:"request"`
	ReviewID string                    `json:"reviewId"`
}

func (s *Service) ConfirmSync(ctx context.Context, request ConfirmSyncRequest) (marketdata.SyncStartResultDTO, error) {
	result, err := s.app.ConfirmMarketDataSync(ctx, request.Request.ApplicationRequest(), request.ReviewID)
	return marketdata.SyncStartResultDTO{
		Job: marketdata.SyncSnapshotDTO(result.Job), Conflict: result.Conflict, Attached: result.Attached, Reason: result.Reason,
	}, apierror.Wrap(err)
}

type SyncJobRequest struct {
	JobID string `json:"jobId,omitempty"`
}

type SyncJobDTO struct {
	Job *marketdata.SyncJobDTO `json:"job,omitempty"`
}

func (s *Service) SyncJob(request SyncJobRequest) SyncJobDTO {
	if request.JobID == "" {
		return syncJobDTO(s.app.GetCurrentSyncJob())
	}
	return syncJobDTO(s.app.GetSyncJob(request.JobID))
}

func (s *Service) CancelSync(jobID string) SyncJobDTO {
	return syncJobDTO(s.app.CancelSyncJob(jobID))
}

func syncJobDTO(snapshot application.SyncJobSnapshot, found bool) SyncJobDTO {
	if !found {
		return SyncJobDTO{}
	}
	job := marketdata.SyncSnapshotDTO(snapshot)
	return SyncJobDTO{Job: &job}
}
