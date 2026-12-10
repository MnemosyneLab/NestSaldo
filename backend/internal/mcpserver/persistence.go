package mcpserver

import (
	"os"
	"path/filepath"
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func configurationKey(path string) string {
	if filepath.Base(path) == "connection.json" {
		return settings.MCPConnectionKey
	}
	if filepath.Base(filepath.Dir(path)) == "plans" {
		return "mcp.plan." + strings.TrimSuffix(filepath.Base(path), ".json")
	}
	return "mcp.operation." + strings.TrimSuffix(filepath.Base(path), ".json")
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
	return s.repository.SaveConfiguration(configurationKey(path), data)
}
