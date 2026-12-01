package backup

import (
	"os"
	"path/filepath"
	"testing"
)

func TestPublishDoesNotOverwriteNewlyAppearedFile(t *testing.T) {
	dir := t.TempDir()
	staged := filepath.Join(dir, "staged")
	target := filepath.Join(dir, "destination")
	for _, path := range []string{staged, target} {
		if err := os.WriteFile(path, []byte(filepath.Base(path)), 0600); err != nil {
			t.Fatal(err)
		}
	}
	cleanup, err := publishBackup(staged, target, nil)
	if err == nil || !cleanup {
		t.Fatal("expected an exclusive creation conflict")
	}
	current, err := os.ReadFile(target)
	if err != nil || string(current) != "destination" {
		t.Fatalf("destination changed: %q, %v", current, err)
	}
}
