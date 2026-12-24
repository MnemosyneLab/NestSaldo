package mcpserver

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

type blockingReceiptStore struct {
	*sqlite.ConfigurationRepository
	id      string
	entered chan struct{}
	release chan struct{}
}

func (s *blockingReceiptStore) LoadConfiguration(key string) ([]byte, bool, error) {
	if key == "mcp.operation."+s.id {
		close(s.entered)
		<-s.release
	}
	return s.ConfigurationRepository.LoadConfiguration(key)
}

func TestCloseDrainsAnAdmittedReceiptReadBeforeReopen(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "ledger.sqlite")
	db, err := sqlite.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	repo := &blockingReceiptStore{sqlite.NewConfigurationRepository(db), uuid.NewString(), make(chan struct{}), make(chan struct{})}
	server := New(application.NewService(sqlite.NewRepository(db)), dir, nil, repo)
	defer server.Close()
	released := false
	defer func() {
		if !released {
			close(repo.release)
		}
	}()
	if _, err := server.Enable(ReadOnly); err != nil {
		t.Fatal(err)
	}
	client := connect(t, server)
	gotReply := make(chan struct{})
	go func() {
		_, _ = client.CallTool(t.Context(), &mcp.CallToolParams{Name: "get_operation", Arguments: IDInput{ID: repo.id}})
		close(gotReply)
	}()
	select {
	case <-repo.entered:
	case <-time.After(5 * time.Second):
		t.Fatal("receipt read did not reach the store")
	}
	closed := make(chan error, 1)
	go func() {
		server.Close()
		closed <- db.Close()
	}()
	select {
	case <-gotReply: // the listener has disconnected the client
	case <-time.After(5 * time.Second):
		t.Fatal("client was not disconnected during shutdown")
	}
	select {
	case <-closed:
		t.Fatal("close returned while the receipt reader still owned the ledger")
	case <-time.After(30 * time.Millisecond):
	}
	close(repo.release)
	released = true
	select {
	case err := <-closed:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("close did not finish after the reader exited")
	}
	reopened, err := sqlite.OpenExisting(path)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	newServer := New(application.NewService(sqlite.NewRepository(reopened)), dir, nil, sqlite.NewConfigurationRepository(reopened))
	defer newServer.Close()
	if err := newServer.Resume(); err != nil || !newServer.Status().Running {
		t.Fatalf("reopen failed: %v", err)
	}
	call(t, connect(t, newServer), "get_operation", IDInput{ID: uuid.NewString()}, true)
}

type countingReceiptStore struct {
	*sqlite.ConfigurationRepository
	reads int
}

func (s *countingReceiptStore) RecentOperationSummaries(limit int) ([]settings.MCPOperationSummary, error) {
	s.reads++
	return s.ConfigurationRepository.RecentOperationSummaries(limit)
}

func (s *countingReceiptStore) LoadConfiguration(key string) ([]byte, bool, error) {
	s.reads++
	return s.ConfigurationRepository.LoadConfiguration(key)
}

func TestRecentOperationsProjectsLatestTwenty(t *testing.T) {
	db, err := sqlite.Open(filepath.Join(t.TempDir(), "ledger.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	repo := &countingReceiptStore{ConfigurationRepository: sqlite.NewConfigurationRepository(db)}
	server := New(nil, t.TempDir(), nil, repo)
	for i := range 24 {
		id := fmt.Sprintf("00000000-0000-4000-8000-%012d", i)
		created := time.Unix(0, int64(i/2)).UTC().Format(time.RFC3339Nano)
		path, err := server.operationPath(id)
		if err != nil {
			t.Fatal(err)
		}
		if err = server.writePrivate(path, Operation{ID: id, CreatedAt: created, Status: "pending", Tool: "test_receipt"}); err != nil {
			t.Fatal(err)
		}
	}
	got, err := server.RecentOperations()
	if err != nil || len(got) != 20 {
		t.Fatalf("recent receipt count %d: %v", len(got), err)
	}
	if repo.reads != 1 {
		t.Fatalf("recent operations made %d repository reads", repo.reads)
	}
	for i, op := range got {
		if want := fmt.Sprintf("00000000-0000-4000-8000-%012d", 23-i); op.ID != want || op.Status != "unknown" || op.Tool != "test_receipt" {
			t.Fatalf("receipt %d: %#v, want %s", i, op, want)
		}
	}
}

func TestSQLitePlanDoesNotCollideWithOperationReceipt(t *testing.T) {
	t.Parallel()
	db, err := sqlite.Open(filepath.Join(t.TempDir(), "plans.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	repo := sqlite.NewConfigurationRepository(db)
	s := New(nil, t.TempDir(), nil, repo)
	id := uuid.NewString()
	planPath := filepath.Join(s.dir, "plans", id+".json")
	if err := s.writePrivate(planPath, changePlan{ID: id, Version: "reviewed"}); err != nil {
		t.Fatal(err)
	}
	operationPath, err := s.operationPath(id)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.writePrivate(operationPath, Operation{ID: id, Tool: "commit_change", Status: "succeeded"}); err != nil {
		t.Fatal(err)
	}
	// A new service with another directory must read the same database plan,
	// while the settings list only includes the actual operation receipt.
	restarted := New(nil, t.TempDir(), nil, repo)
	raw, err := restarted.readPrivate(filepath.Join(restarted.dir, "plans", id+".json"))
	if err != nil {
		t.Fatal(err)
	}
	var plan changePlan
	if err := jsoncodec.Unmarshal(raw, &plan); err != nil {
		t.Fatal(err)
	}
	if plan.ID != id || plan.Version != "reviewed" {
		t.Fatalf("plan was overwritten: %+v", plan)
	}
	operations, err := restarted.RecentOperations()
	if err != nil || len(operations) != 1 || operations[0].Tool != "commit_change" {
		t.Fatalf("operations = %+v, %v", operations, err)
	}
}

func TestSQLiteUsesDatabaseConfigurationAndReceipts(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	legacy := filepath.Join(dir, "agent")
	db, err := sqlite.Open(filepath.Join(dir, "data.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	repo := sqlite.NewConfigurationRepository(db)
	cfg := Config{Mode: ReadOnly, InstanceID: uuid.NewString(), Token: strings.Repeat("a", 64), Port: 12345}
	connection := filepath.Join(legacy, "connection.json")
	if err := writePrivateJSON(connection, cfg); err != nil {
		t.Fatal(err)
	}
	id := uuid.NewString()
	receipt := filepath.Join(legacy, "operations", id+".json")
	if err := writePrivateJSON(receipt, Operation{ID: id, Status: "pending", Tool: "create_member"}); err != nil {
		t.Fatal(err)
	}
	s := New(nil, legacy, nil, repo)
	if err := s.Resume(); err != nil {
		t.Fatal(err)
	}
	if s.config != (Config{Mode: ReadOnly}) {
		t.Fatal("file credentials were imported into the database session")
	}
	if _, err := s.GetOperation(id); err == nil {
		t.Fatal("file receipt was loaded into the database session")
	}
	if err := s.writePrivate(connection, cfg); err != nil {
		t.Fatal(err)
	}
	if err := s.writePrivate(receipt, Operation{ID: id, Status: "pending", Tool: "create_member"}); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{connection, receipt} {
		if _, err := os.Stat(path); err != nil {
			t.Fatal("file was changed by the database session", err)
		}
	}
	// All directory JSON can disappear; the same database retains identity and receipts.
	restarted := New(nil, filepath.Join(dir, "new-location"), nil, repo)
	if err := restarted.Resume(); err != nil {
		t.Fatal(err)
	}
	if restarted.config != cfg {
		t.Fatal("connection lost after directory change")
	}
	op, err := restarted.GetOperation(id)
	if err != nil || op.Status != "unknown" {
		t.Fatal("pending receipt lost", err)
	}
	recent, err := restarted.RecentOperations()
	if err != nil || len(recent) != 1 {
		t.Fatal("receipt missing", err)
	}
	cfg.Token = ""
	if err := s.writePrivate(connection, cfg); err != nil {
		t.Fatal(err)
	}
	if err := writePrivateJSON(connection, Config{Mode: ReadOnly, Token: "obsolete-token"}); err != nil {
		t.Fatal(err)
	}
	if err := s.Resume(); err != nil {
		t.Fatal(err)
	}
	if s.config.Token != "" {
		t.Fatal("stale legacy token resurrected")
	}
}

func TestRecentMemberCreationReplaysAfterReceiptPruning(t *testing.T) {
	s, app, _, _ := wealthReportMCPFixture(t)
	if _, err := s.Enable(ReadWrite); err != nil {
		t.Fatal(err)
	}
	c := connect(t, s)
	args := map[string]any{"operationId": uuid.NewString(), "input": map[string]string{"name": "Bob"}}
	create := func() string {
		data := call(t, c, "create_member", args, false)["data"].(map[string]any)
		return data["result"].(map[string]any)["id"].(string)
	}
	first := create()
	later := time.Now().UTC().Add(time.Hour)
	for i := range 200 {
		op := Operation{ID: uuid.NewString(), Tool: "create_member", Status: "succeeded",
			CreatedAt: later.Add(time.Duration(i) * time.Second).Format(time.RFC3339Nano)}
		raw, err := jsoncodec.Marshal(op)
		if err != nil {
			t.Fatal(err)
		}
		if err := s.repository.SaveConfiguration(settings.MCPOperationKeyPrefix+op.ID, raw); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := s.repository.(mcpStatePruner).PruneMCPState(later.Add(6*24*time.Hour), mcpKeepNewestOperations); err != nil {
		t.Fatal(err)
	}
	replay := create()
	members, err := app.ListMembers(t.Context(), false)
	if err != nil {
		t.Fatal(err)
	}
	if first != replay || len(members) != 2 {
		t.Fatalf("first member %s, replay %s, got %d members, want Alice and Bob", first, replay, len(members))
	}
}
