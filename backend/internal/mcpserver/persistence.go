package mcpserver

import (
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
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

type configurationEntry string

func (e configurationEntry) Name() string      { return string(e) }
func (e configurationEntry) IsDir() bool       { return false }
func (e configurationEntry) Type() os.FileMode { return 0 }
func (e configurationEntry) Info() (os.FileInfo, error) {
	return nil, errors.New("configuration has no file metadata")
}
func (s *Service) operationFiles() ([]os.DirEntry, error) {
	if s.repository == nil {
		return os.ReadDir(filepath.Join(s.dir, "operations"))
	}
	values, err := s.repository.ListConfiguration("mcp.operation.")
	if err != nil {
		return nil, err
	}
	entries := make([]os.DirEntry, 0, len(values))
	for key := range values {
		entries = append(entries, configurationEntry(strings.TrimPrefix(key, "mcp.operation.")+".json"))
	}
	return entries, nil
}
