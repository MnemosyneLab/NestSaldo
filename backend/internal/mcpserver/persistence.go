package mcpserver

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

const (
	mcpStatePruneInterval   = 5 * time.Minute
	mcpKeepNewestOperations = 200
)

type mcpStatePruner interface {
	PruneMCPState(now time.Time, keepNewest int) (int64, error)
}

func configurationKey(path string) string {
	if filepath.Base(path) == "connection.json" {
		return settings.MCPConnectionKey
	}
	if filepath.Base(filepath.Dir(path)) == "plans" {
		return settings.MCPPlanKeyPrefix + strings.TrimSuffix(filepath.Base(path), ".json")
	}
	return settings.MCPOperationKeyPrefix + strings.TrimSuffix(filepath.Base(path), ".json")
}
func (s *Service) readPrivate(path string) ([]byte, error) {
	if s.repository == nil {
		return os.ReadFile(path)
	}
	value, found, err := s.repository.LoadConfiguration(configurationKey(path))
	if err != nil {
		return nil, err
	}
	if !found {
		return nil, os.ErrNotExist
	}
	return value, nil
}

func (s *Service) checkWriteRequest(ctx context.Context) error {
	if generation, ok := ctx.Value(requestGenerationKey{}).(uint64); ok &&
		(s.restoreRevoked.Load() || !s.contexts.active(generation)) {
		return fail("unauthorized", "connection authorization changed")
	}
	return ctx.Err()
}

func (s *Service) savePreviewPlan(ctx context.Context, id string, plan any) error {
	return s.app.WithPrivateConfiguration(ctx, func(ctx context.Context) error {
		if err := s.checkWriteRequest(ctx); err != nil {
			return err
		}
		return s.writePrivate(filepath.Join(s.dir, "plans", id+".json"), plan)
	})
}

// Callers hold the application permit through this write and any pruning.
// Receipt finalization must still run if the client has disconnected.
func (s *Service) writePrivate(path string, value any) error {
	if s.repository == nil {
		return writePrivateJSON(path, value)
	}
	data, err := jsoncodec.Marshal(value)
	if err != nil {
		return err
	}
	key := configurationKey(path)
	if err := s.repository.SaveConfiguration(key, data); err != nil {
		return err
	}
	if strings.HasPrefix(key, settings.MCPPlanKeyPrefix) || strings.HasPrefix(key, settings.MCPOperationKeyPrefix) {
		s.maybePruneMCPState()
	}
	return nil
}

func (s *Service) maybePruneMCPState() {
	pruner, ok := s.repository.(mcpStatePruner)
	if !ok {
		return
	}
	now := time.Now().UTC()
	nowSec := now.Unix()
	prev := s.lastPrunedUnix.Load()
	if prev != 0 && nowSec-prev < int64(mcpStatePruneInterval/time.Second) {
		return
	}
	if !s.lastPrunedUnix.CompareAndSwap(prev, nowSec) {
		return
	}
	_, _ = pruner.PruneMCPState(now, mcpKeepNewestOperations)
}
