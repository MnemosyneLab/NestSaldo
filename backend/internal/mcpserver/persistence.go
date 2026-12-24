package mcpserver

import (
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

const (
	mcpStatePruneInterval      = 5 * time.Minute
	mcpMaxCompletedOperations  = 200
)

type mcpStatePruner interface {
	PruneMCPState(now time.Time, maxCompletedOperations int) (int64, error)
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
	_, _ = pruner.PruneMCPState(now, mcpMaxCompletedOperations)
}
