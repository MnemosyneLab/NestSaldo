package settings

import (
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/version"
)

const (
	DatabasePathEnv = "NESTWORTHUI_DATABASE_PATH"
	SettingsPathEnv = "NESTWORTHUI_SETTINGS_PATH"
)

func DefaultStore() (*Store, error) {
	path, err := applicationPath(SettingsPathEnv, "preferences.json")
	if err != nil {
		return nil, err
	}
	return NewStore(path), nil
}

// DefaultDatabasePath locates the ledger for the native app.
func DefaultDatabasePath() (string, error) {
	return applicationPath(DatabasePathEnv, "ledger.sqlite3")
}

func applicationPath(override, name string) (string, error) {
	if path := strings.TrimSpace(os.Getenv(override)); path != "" {
		return path, nil
	}
	directory, err := os.UserConfigDir()
	if err != nil || directory == "" {
		return "", errors.New("application data directory is unavailable")
	}
	return filepath.Join(directory, version.AppID, name), nil
}
