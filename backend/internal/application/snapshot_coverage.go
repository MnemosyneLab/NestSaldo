package application

import (
	"context"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// Plan requested coverage from actual rows and the existing durable dirty range,
// rather than using its global completion watermark as proof of coverage.
// This runs inside the same application coordinator as capture/publication.
func (s *Service) ensureSnapshotCoverage(ctx context.Context, householdID domain.HouseholdID, left, right string) error {
	_, generationAware := s.repository.(GenerationAwareSnapshotRepository)
	state, err := s.repository.DailySnapshotState(ctx, householdID)
	if err != nil {
		return err
	}
	start, startErr := time.Parse("2006-01-02", left)
	end, endErr := time.Parse("2006-01-02", right)
	if startErr != nil || endErr != nil || end.Before(start) {
		return &domain.Error{Code: domain.ErrValidation, Field: "dateRange", Message: "snapshot date range is invalid"}
	}
	coverage, err := s.listSnapshotCoverage(ctx, householdID, start, end)
	if err != nil {
		return err
	}
	present := make(map[string]domain.DailySnapshotCoverage, len(coverage))
	for _, entry := range coverage {
		present[entry.LocalDate] = entry
	}
	var gapStart time.Time
	rebuildGap := func(gapEnd time.Time) error {
		for cursor := gapStart; !cursor.After(gapEnd); {
			chunkEnd := cursor.AddDate(0, 0, 30)
			if chunkEnd.After(gapEnd) {
				chunkEnd = gapEnd
			}
			if _, err := s.RebuildHistoricalSnapshots(ctx, cursor.Format("2006-01-02"), chunkEnd.Format("2006-01-02")); err != nil {
				return err
			}
			cursor = chunkEnd.AddDate(0, 0, 1)
		}
		gapStart = time.Time{}
		return nil
	}
	for day := start; !day.After(end); day = day.AddDate(0, 0, 1) {
		if err := ctx.Err(); err != nil {
			return err
		}
		key := day.Format("2006-01-02")
		entry, exists := present[key]
		if !exists || !usableDailySnapshotCoverage(entry, state, key, generationAware) {
			if gapStart.IsZero() {
				gapStart = day
			}
		} else if !gapStart.IsZero() {
			if err := rebuildGap(day.AddDate(0, 0, -1)); err != nil {
				return err
			}
		}
	}
	if !gapStart.IsZero() {
		if err := rebuildGap(end); err != nil {
			return err
		}
	}
	// Even a no-op or a rebuild without a dirty prefix must reject a plan made
	// before a concurrent source revision. Batches retain their own generation
	// guards; this also catches revisions between batches or coverage reads.
	current, err := s.repository.DailySnapshotState(ctx, householdID)
	if err != nil {
		return err
	}
	if current.InputGeneration != state.InputGeneration {
		return &domain.Error{Code: domain.ErrConflict, Field: "inputGeneration", Message: "snapshot input generation changed during rebuild"}
	}
	// The existing per-day save consumes only a matching dirty prefix and keeps
	// the watermark monotonic. Its range-completion operation assumes every day
	// from dirty_from through target was rebuilt: only invoke it when this request
	// actually covered that prefix. A later request must retain earlier pending
	// days, even if its own snapshots now reflect the same corrected facts.
	if state.DirtyFrom != nil && *state.DirtyFrom >= left && *state.DirtyFrom <= right {
		return s.WithWrite(ctx, func(ctx context.Context) error {
			if generationRepo, ok := s.repository.(GenerationAwareSnapshotRepository); ok {
				return generationRepo.CompleteDailySnapshotRangeAtGeneration(ctx, householdID, right, s.clock(), state.InputGeneration)
			}
			return s.repository.CompleteDailySnapshotRange(ctx, householdID, right, s.clock())
		})
	}
	return nil
}

func (s *Service) listSnapshotCoverage(ctx context.Context, householdID domain.HouseholdID, start, end time.Time) ([]domain.DailySnapshotCoverage, error) {
	if reader, ok := s.repository.(SnapshotCoverageRepository); ok {
		return reader.ListDailyValuationSnapshotCoverage(ctx, householdID, start, end, snapshotContentHashVersion+":", fundingGapSnapshotHashPrefix, fundingCashAfterProductStart)
	}
	snapshots, err := s.repository.ListDailyValuationSnapshots(ctx, householdID, start, end)
	if err != nil {
		return nil, err
	}
	result := make([]domain.DailySnapshotCoverage, len(snapshots))
	for i, snapshot := range snapshots {
		result[i] = domain.DailySnapshotCoverage{
			LocalDate:             snapshot.LocalDate,
			Revision:              snapshot.Revision,
			ContentHash:           snapshot.ContentHash,
			InputGeneration:       snapshot.InputGeneration,
			ResolverPolicyVersion: snapshot.ResolverPolicyVersion,
			Complete:              snapshot.Complete,
			HasFundingGapItem:     fundingGapItemReason(snapshot.Items...) != "",
		}
	}
	return result, nil
}

// A dirty range can include rows already rebuilt for the current input generation.
func usableDailySnapshot(snapshot domain.DailyValuationSnapshot, state domain.DailySnapshotState, date, left string, generationAware bool) bool {
	return usableDailySnapshotCoverage(domain.DailySnapshotCoverage{
		LocalDate:             snapshot.LocalDate,
		Revision:              snapshot.Revision,
		ContentHash:           snapshot.ContentHash,
		InputGeneration:       snapshot.InputGeneration,
		ResolverPolicyVersion: snapshot.ResolverPolicyVersion,
		Complete:              snapshot.Complete,
		HasFundingGapItem:     fundingGapItemReason(snapshot.Items...) != "",
	}, state, date, generationAware)
}

func usableDailySnapshotCoverage(coverage domain.DailySnapshotCoverage, state domain.DailySnapshotState, date string, generationAware bool) bool {
	dirty := state.DirtyFrom != nil && date >= *state.DirtyFrom && (state.DirtyTo == nil || date <= *state.DirtyTo)
	if dirty && generationAware && state.InputGeneration > 0 && coverage.InputGeneration == state.InputGeneration {
		dirty = false
	}
	return !dirty && !snapshotCoverageNeedsRebuild(coverage) && coverage.ResolverPolicyVersion == domain.MarketDataResolverPolicy
}

func snapshotCoverageNeedsRebuild(coverage domain.DailySnapshotCoverage) bool {
	return snapshotHashNeedsRebuild(coverage.ContentHash) ||
		(coverage.HasFundingGapItem && !strings.HasPrefix(coverage.ContentHash, fundingGapSnapshotHashPrefix))
}
