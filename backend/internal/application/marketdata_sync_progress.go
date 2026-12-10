package application

import (
	"strings"
	"time"
)

// SyncJobProgress is a coherent scalar projection of one process-local job.
// It includes the original request and enough information to render progress
// while omitting target evidence. Counts do not imply complete financial data.
type SyncJobProgress struct {
	JobID               string
	Scope               SyncRequest
	Sequence            int
	Phase               string
	Outcome             string
	EstimatedRequests   int
	CompletedRequests   int
	TargetCount         int
	CompletedTargets    int
	SnapshotDaysPlanned int
	SnapshotDaysRebuilt int
	CommittedBatches    int
	ItemCount           int
	BlockerCount        int
	PrerequisiteCount   int
	FirstBlockerReason  string
	ErrorCode           string
	NextEligibilityAt   *time.Time
}

// GetSyncJobProgress reads the exact requested job under the same lock as full
// snapshots. Work and allocation do not grow with retained evidence; the only
// pointer is detached before releasing the lock. Full evidence still uses
// GetSyncJob and its defensive Clone.
func (s *Service) GetSyncJobProgress(jobID string) (SyncJobProgress, bool) {
	s.syncMu.Lock()
	defer s.syncMu.Unlock()
	return syncJobProgress(s.syncJobs[strings.TrimSpace(jobID)])
}

func (s *Service) GetCurrentSyncJobProgress() (SyncJobProgress, bool) {
	s.syncMu.Lock()
	defer s.syncMu.Unlock()
	return syncJobProgress(s.syncJobs[s.currentSyncID])
}

func syncJobProgress(job *syncJobState) (SyncJobProgress, bool) {
	if job == nil {
		return SyncJobProgress{}, false
	}
	snap := &job.snapshot
	progress := SyncJobProgress{
		JobID: snap.JobID, Scope: snap.Scope, Sequence: snap.Sequence, Phase: snap.Phase, Outcome: snap.Outcome,
		EstimatedRequests: snap.EstimatedRequests, CompletedRequests: snap.CompletedRequests,
		TargetCount: snap.TargetCount, CompletedTargets: snap.CompletedTargets,
		SnapshotDaysPlanned: snap.SnapshotDaysPlanned, SnapshotDaysRebuilt: snap.SnapshotDaysRebuilt,
		CommittedBatches: snap.CommittedBatches, ItemCount: len(snap.Items), BlockerCount: len(snap.Blockers), PrerequisiteCount: len(snap.Prerequisites),
		ErrorCode: snap.ErrorCode,
	}
	if len(snap.Blockers) != 0 {
		progress.FirstBlockerReason = snap.Blockers[0].Reason
	} else if len(snap.Prerequisites) != 0 {
		progress.FirstBlockerReason = snap.Prerequisites[0].Reason
	}
	if snap.NextEligibilityAt != nil {
		at := *snap.NextEligibilityAt
		progress.NextEligibilityAt = &at
	}
	return progress, true
}
