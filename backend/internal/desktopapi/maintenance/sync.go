package maintenance

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/marketdata"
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
	JobID        string `json:"jobId,omitempty"`
	ProgressOnly bool   `json:"progressOnly,omitempty"`
}

type SyncJobDTO struct {
	Job      *marketdata.SyncJobDTO `json:"job,omitempty"`
	Progress *SyncJobProgressDTO    `json:"progress,omitempty"`
}

type SyncJobProgressDTO struct {
	JobID               string                    `json:"jobId"`
	Sequence            int                       `json:"sequence"`
	Phase               string                    `json:"phase"`
	Outcome             string                    `json:"outcome"`
	Scope               marketdata.SyncRequestDTO `json:"scope"`
	EstimatedRequests   int                       `json:"estimatedRequests"`
	CompletedRequests   int                       `json:"completedRequests"`
	TargetCount         int                       `json:"targetCount"`
	CompletedTargets    int                       `json:"completedTargets"`
	SnapshotDaysPlanned int                       `json:"snapshotDaysPlanned"`
	SnapshotDaysRebuilt int                       `json:"snapshotDaysRebuilt"`
	CommittedBatches    int                       `json:"committedBatches"`
	ItemCount           int                       `json:"itemCount"`
	BlockerCount        int                       `json:"blockerCount"`
	PrerequisiteCount   int                       `json:"prerequisiteCount"`
	FirstBlockerReason  string                    `json:"firstBlockerReason,omitempty"`
	NextEligibilityAt   string                    `json:"nextEligibilityAt,omitempty"`
	ErrorCode           string                    `json:"errorCode,omitempty"`
}

func (s *Service) SyncJob(request SyncJobRequest) SyncJobDTO {
	if request.ProgressOnly {
		if request.JobID == "" {
			return syncJobProgressDTO(s.app.GetCurrentSyncJobProgress())
		}
		return syncJobProgressDTO(s.app.GetSyncJobProgress(request.JobID))
	}
	if request.JobID == "" {
		return syncJobDTO(s.app.GetCurrentSyncJob())
	}
	return syncJobDTO(s.app.GetSyncJob(request.JobID))
}

func syncJobProgressDTO(progress application.SyncJobProgress, found bool) SyncJobDTO {
	if !found {
		return SyncJobDTO{}
	}
	dto := &SyncJobProgressDTO{
		JobID: progress.JobID, Sequence: progress.Sequence, Phase: progress.Phase, Outcome: progress.Outcome,
		Scope:             marketdata.SyncScopeDTO(progress.Scope),
		EstimatedRequests: progress.EstimatedRequests, CompletedRequests: progress.CompletedRequests,
		TargetCount: progress.TargetCount, CompletedTargets: progress.CompletedTargets,
		SnapshotDaysPlanned: progress.SnapshotDaysPlanned, SnapshotDaysRebuilt: progress.SnapshotDaysRebuilt,
		CommittedBatches: progress.CommittedBatches, ItemCount: progress.ItemCount, BlockerCount: progress.BlockerCount,
		PrerequisiteCount: progress.PrerequisiteCount, FirstBlockerReason: progress.FirstBlockerReason, ErrorCode: progress.ErrorCode,
	}
	if progress.NextEligibilityAt != nil {
		dto.NextEligibilityAt = progress.NextEligibilityAt.UTC().Format(time.RFC3339)
	}
	return SyncJobDTO{Progress: dto}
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
