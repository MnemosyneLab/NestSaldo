package backup

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/mcpserver"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
)

// Old archives contain the then-current MCP authorization in SQLite. Exercise
// the real journal/install/resume boundary without using or sending a token.
func TestRestoreRequiresFreshMCPAuthorization(t *testing.T) {
	for _, tc := range []struct {
		name           string
		hasConnection  bool
		resumeVerified bool
		rollback       bool
	}{
		{"confirmed", true, false, false},
		{"prior-version-verified-journal", true, true, false},
		{"missing-connection", false, false, false},
		{"invalid-replacement-rolls-back", true, false, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			sourceDir, targetDir := t.TempDir(), t.TempDir()
			source := filepath.Join(sourceDir, "ledger.sqlite3")
			target := filepath.Join(targetDir, "ledger.sqlite3")
			sourceGrant := &mcpserver.Config{
				Enabled: true, Mode: mcpserver.ReadWrite, Port: 39107,
				Token: strings.Repeat("a", 64), InstanceID: "00000000-0000-4000-8000-000000000001",
			}
			if !tc.hasConnection {
				sourceGrant = nil
			}
			originalGrant := &mcpserver.Config{Mode: mcpserver.ReadOnly, InstanceID: "00000000-0000-4000-8000-000000000002"}
			sourceBytes := seedRestoreAuthorization(t, source, sourceGrant, "create_group")
			targetBytes := seedRestoreAuthorization(t, target, originalGrant, "create_member")
			presentation := []byte("{}")
			pkg := Package{Manifest: NewManifest(time.Now(), sourceBytes, presentation, sqlite.EntityCounts{}), Database: sourceBytes, Settings: presentation}
			archive := filepath.Join(sourceDir, "archive"+FileExt)
			if err := WritePackage(archive, pkg); err != nil {
				t.Fatal(err)
			}
			archivedBytes := restoreFileBytes(t, archive)
			verified, err := ReadPackage(archive)
			if err != nil {
				t.Fatal(err)
			}
			if err := InstallRestore(t.Context(), target, verified, nil, RestoreClasses{}, time.Now()); err != nil {
				t.Fatal(err)
			}
			journal, err := ReadJournal(target)
			if err != nil {
				t.Fatal(err)
			}
			if tc.resumeVerified {
				journal.State = StateVerified
				if err := WriteJournal(target, journal); err != nil {
					t.Fatal(err)
				}
			}
			safety := filepath.Join(targetDir, journal.SafetyName)
			if tc.rollback {
				if err := os.WriteFile(target, []byte("damaged synthetic replacement"), 0600); err != nil {
					t.Fatal(err)
				}
			}
			// The no-preference-store path also has to fence archived credentials.
			if err := ReconcileOnStartup(target, nil); err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(restoreFileBytes(t, archive), archivedBytes) || !bytes.Equal(restoreFileBytes(t, source), sourceBytes) {
				t.Fatal("restore modified its source archive or ledger")
			}
			if tc.rollback {
				if !bytes.Equal(restoreFileBytes(t, target), targetBytes) {
					t.Fatal("rollback changed original authorization or ledger")
				}
				return
			}
			if !bytes.Equal(restoreFileBytes(t, safety), targetBytes) {
				t.Fatal("restore modified the safety copy")
			}
			for range 2 {
				if err := ReconcileOnStartup(target, nil); err != nil {
					t.Fatal(err)
				}
				verifyRestoredAuthorization(t, target)
			}
		})
	}
}

func seedRestoreAuthorization(t *testing.T, path string, grant *mcpserver.Config, tool string) []byte {
	t.Helper()
	db, err := sqlite.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	repo := sqlite.NewConfigurationRepository(db)
	if grant != nil {
		raw, err := jsoncodec.Marshal(grant)
		if err != nil {
			t.Fatal(err)
		}
		if err := repo.SaveConfiguration(settings.MCPConnectionKey, raw); err != nil {
			t.Fatal(err)
		}
	}
	const operationID = "00000000-0000-4000-8000-000000000003"
	receipt, err := jsoncodec.Marshal(mcpserver.Operation{ID: operationID, Tool: tool, Status: "succeeded",
		Hash: strings.Repeat("b", 64), CreatedAt: "2026-10-01T12:00:00Z"})
	if err != nil {
		t.Fatal(err)
	}
	if err := repo.SaveConfiguration("mcp.operation."+operationID, receipt); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	return restoreFileBytes(t, path)
}

func verifyRestoredAuthorization(t *testing.T, target string) {
	t.Helper()
	db, err := sqlite.Open(target)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	repo := sqlite.NewConfigurationRepository(db)
	if _, found, err := repo.LoadConfiguration(settings.MCPConnectionKey); err != nil || found {
		t.Fatal("restored ledger retained archived connection authorization")
	}
	server := mcpserver.New(application.NewService(sqlite.NewRepository(db)), filepath.Dir(target), nil, repo)
	defer server.Close()
	if err := server.Resume(); err != nil {
		t.Fatal("MCP startup failed")
	}
	receipts, err := server.RecentOperations()
	if err != nil || len(receipts) != 1 || receipts[0].Tool != "create_group" || receipts[0].Status != "succeeded" {
		t.Fatal("restored operation summary does not match the source")
	}
	state := server.Status()
	if state.Running || state.Endpoint != "" || state.InstanceID != "" || state.Error != "" {
		t.Fatal("MCP resumed a listener or retained the archived host identity")
	}
}

func restoreFileBytes(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return data
}
