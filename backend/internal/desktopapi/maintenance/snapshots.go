package maintenance

import (
	"context"
	"sync"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func (s *Service) SnapshotState(ctx context.Context) (history.DailySnapshotStateDTO, error) {
	return history.NewService(s.app).DailySnapshotState(ctx, "")
}

type SnapshotReviewRequest struct {
	StartDate string `json:"startDate"`
	EndDate   string `json:"endDate"`
}

type SnapshotChunkDTO struct {
	StartDate string `json:"startDate"`
	EndDate   string `json:"endDate"`
	DayCount  int    `json:"dayCount"`
}

type SnapshotReviewDTO struct {
	SnapshotReviewRequest
	PlanID   string             `json:"planId"`
	DayCount int                `json:"dayCount"`
	Chunks   []SnapshotChunkDTO `json:"chunks"`
}

type SnapshotConfirmRequest struct {
	PlanID     string `json:"planId"`
	ChunkIndex int    `json:"chunkIndex"`
}

type SnapshotConfirmDTO struct {
	SnapshotChunkDTO
	RebuiltCount  int  `json:"rebuiltCount"`
	CompletedDays int  `json:"completedDays"`
	Done          bool `json:"done"`
}

type snapshotReview struct {
	mu             sync.Mutex
	version        string
	expires        time.Time
	chunks         []application.SnapshotRepairChunk
	receipts       []SnapshotConfirmDTO
	completedDays  int
	pendingRebuilt int
}

const snapshotReviewTTL = 15 * time.Minute

func (s *Service) ReviewSnapshots(ctx context.Context, request SnapshotReviewRequest) (SnapshotReviewDTO, error) {
	chunks, token, err := s.app.ReviewSnapshotRepair(ctx, request.StartDate, request.EndDate)
	if err != nil {
		return SnapshotReviewDTO{}, apierror.Wrap(err)
	}
	result := SnapshotReviewDTO{SnapshotReviewRequest: request, Chunks: make([]SnapshotChunkDTO, 0, len(chunks))}
	for _, chunk := range chunks {
		result.DayCount += chunk.DayCount
		result.Chunks = append(result.Chunks, snapshotChunkDTO(chunk))
	}
	result.PlanID = s.snapshots.Put(&snapshotReview{version: token, chunks: chunks, expires: time.Now().Add(snapshotReviewTTL)})
	return result, nil
}

func (s *Service) ConfirmSnapshot(ctx context.Context, request SnapshotConfirmRequest) (SnapshotConfirmDTO, error) {
	plan, err := s.snapshots.Get(request.PlanID)
	if err != nil {
		return SnapshotConfirmDTO{}, apierror.Wrap(err)
	}
	plan.mu.Lock()
	defer plan.mu.Unlock()
	index := request.ChunkIndex
	if index < 0 || index >= len(plan.chunks) {
		return SnapshotConfirmDTO{}, apierror.Wrap(invalid("chunkIndex", "choose a planned snapshot chunk"))
	}
	if index < len(plan.receipts) {
		return plan.receipts[index], nil
	}
	if time.Now().After(plan.expires) || index != len(plan.receipts) {
		return SnapshotConfirmDTO{}, apierror.Wrap(&domain.Error{Code: domain.ErrStalePreview, Field: "planId", Message: "request a fresh snapshot repair plan"})
	}
	chunk := plan.chunks[index]
	n, next, err := s.app.ConfirmSnapshotRepairChunk(ctx, chunk, plan.version)
	if next != "" {
		plan.version = next
		plan.pendingRebuilt += n
		plan.expires = time.Now().Add(snapshotReviewTTL)
	}
	if err != nil {
		return SnapshotConfirmDTO{}, apierror.Wrap(err)
	}
	plan.completedDays += chunk.DayCount
	result := SnapshotConfirmDTO{SnapshotChunkDTO: snapshotChunkDTO(chunk), RebuiltCount: plan.pendingRebuilt,
		CompletedDays: plan.completedDays, Done: index+1 == len(plan.chunks)}
	plan.pendingRebuilt = 0
	plan.receipts = append(plan.receipts, result)
	return result, nil
}

func (s *Service) DiscardSnapshot(planID string) { s.snapshots.Delete(planID) }

func snapshotChunkDTO(chunk application.SnapshotRepairChunk) SnapshotChunkDTO {
	return SnapshotChunkDTO{StartDate: chunk.StartDate, EndDate: chunk.EndDate, DayCount: chunk.DayCount}
}
