package application

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type SnapshotRepairChunk struct {
	StartDate string
	EndDate   string
	DayCount  int
}

// ReviewSnapshotRepair plans only closed civil dates. It reads local ledger
// metadata and does not compute or write any snapshots.
func (s *Service) ReviewSnapshotRepair(ctx context.Context, startDate, endDate string) ([]SnapshotRepairChunk, string, error) {
	chunks := []SnapshotRepairChunk{}
	var version string
	err := s.WithRead(ctx, func(ctx context.Context) error {
		start, end, err := snapshotDateBounds(startDate, endDate)
		if err != nil {
			return err
		}
		_, location, err := s.snapshotRebuildContext(ctx, startDate, endDate)
		if err != nil {
			return err
		}
		for anchor := start; !anchor.After(end); anchor = anchor.AddDate(0, 0, snapshotChunkDays) {
			limit := anchor.AddDate(0, 0, snapshotChunkDays-1)
			if limit.After(end) {
				limit = end
			}
			dates, _, err := snapshotRebuildDates(ctx, anchor, limit, location)
			if err != nil {
				return err
			}
			if len(dates) != 0 {
				chunks = append(chunks, SnapshotRepairChunk{StartDate: anchor.Format(time.DateOnly), EndDate: limit.Format(time.DateOnly), DayCount: len(dates)})
			}
		}
		version = s.WorkspaceVersion()
		return nil
	})
	return chunks, version, err
}

// ConfirmSnapshotRepairChunk validates a reviewed range under the same gate
// that fences provider batches, ordinary ledger writes and restoration.
func (s *Service) ConfirmSnapshotRepairChunk(ctx context.Context, chunk SnapshotRepairChunk, reviewedVersion string) (int, string, error) {
	var rebuilt int
	var nextVersion string
	err := s.WithRead(ctx, func(ctx context.Context) error {
		if reviewedVersion == "" || s.WorkspaceVersion() != reviewedVersion {
			return &domain.Error{Code: domain.ErrStalePreview, Field: "planId", Message: "request a fresh snapshot repair plan"}
		}
		return s.WithWrite(ctx, func(ctx context.Context) error {
			var err error
			rebuilt, err = s.RebuildHistoricalSnapshots(ctx, chunk.StartDate, chunk.EndDate)
			// The outer permit releases exactly one write revision. Capture it
			// while holding the gate so another writer cannot advance this plan.
			nextVersion = s.writes.previewTokenOffset(1)
			return err
		})
	})
	return rebuilt, nextVersion, err
}
