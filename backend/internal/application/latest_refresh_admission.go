package application

import (
	"fmt"
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type syncLatestKey struct{}
type latestRefreshRun struct {
	key    string
	done   chan struct{}
	result RefreshResult
}

func refreshConflict(targets []refreshTarget) RefreshResult {
	r := RefreshResult{Items: make([]RefreshTargetResult, 0, len(targets))}
	for _, t := range targets {
		r.Items = append(r.Items, RefreshTargetResult{TargetKey: t.key, Kind: t.kind, Status: RefreshFailed, ErrorCode: domain.ErrConflict})
	}
	return r
}
func (s *Service) admitLatestRefresh(targets []refreshTarget) (*latestRefreshRun, bool, bool) {
	var keys []string
	for _, t := range targets {
		keys = append(keys, fmt.Sprintf("%s:%t:%t:%s:%d:%s:%s", t.key, t.skip, t.cached, t.providerKey, t.instrument.ProviderBindingRevision, t.baseCurrency, t.quoteCurrency))
	}
	key := strings.Join(keys, "\n")
	s.syncMu.Lock()
	defer s.syncMu.Unlock()
	if job := s.syncJobs[s.currentSyncID]; job != nil && job.snapshot.Outcome == SyncOutcomeRunning {
		return nil, false, true
	}
	if s.latestRun != nil {
		return s.latestRun, false, s.latestRun.key != key
	}
	run := &latestRefreshRun{key: key, done: make(chan struct{})}
	s.latestRun = run
	return run, true, false
}
