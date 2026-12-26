// Package mcpserver hosts the local agent boundary. It shares the desktop's
// application service; it never opens the household database independently.
package mcpserver

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const serverName = "nestsaldo"

const ChangedEvent = "agent.data.changed"
const ReconciliationChangedEvent = "agent.reconciliation.changed"
const ReadOnly = "read_only"
const ReadWrite = "read_write"

func validMode(mode string) bool { return mode == ReadOnly || mode == ReadWrite }

type Config struct {
	Enabled    bool   `json:"enabled"`
	Mode       string `json:"mode"`
	Port       int    `json:"port"`
	Token      string `json:"token"`
	InstanceID string `json:"instanceId"`
}
type Status struct {
	Enabled                bool   `json:"enabled"`
	Authorized             bool   `json:"authorized"`
	ConfigurationAvailable bool   `json:"configurationAvailable"`
	Running                bool   `json:"running"`
	Mode                   string `json:"mode"`
	Endpoint               string `json:"endpoint"`
	InstanceID             string `json:"instanceId"`
	Error                  string `json:"error,omitempty"`
}
type Connection struct {
	Endpoint string `json:"endpoint"`
	Token    string `json:"token"`
	JSON     string `json:"json"`
}

type Service struct {
	reconciliationChangedMu sync.RWMutex
	reconciliationChanged   func()
	contexts                *financialContextCache
	reads                   *boundedReadCache
	contextGeneration       uint64
	mu                      sync.Mutex
	operationMu             sync.Mutex
	requestMu               sync.RWMutex
	app                     *application.Service
	dir                     string
	repository              settings.ConfigurationRepository
	config                  Config
	server                  *http.Server
	handler                 *atomic.Pointer[http.Handler]
	restoreRevoked          atomic.Bool
	lastPrunedUnix          atomic.Int64
	listener                net.Listener
	endpoint                string
	lastError               string
	changed                 func()
}

// Directory isolates credentials and receipts for each settings/database pair.
func Directory(settingsPath, databasePath string) string {
	settingsPath, _ = filepath.Abs(settingsPath)
	databasePath, _ = filepath.Abs(databasePath)
	hash := sha256.Sum256([]byte(settingsPath + "\x00" + databasePath))
	return filepath.Join(filepath.Dir(settingsPath), "agent", hex.EncodeToString(hash[:8]))
}
func New(app *application.Service, directory string, changed func(), repositories ...settings.ConfigurationRepository) *Service {
	s := &Service{contexts: newFinancialContextCache(), reads: newBoundedReadCache(), app: app, dir: directory, changed: changed, config: Config{Mode: ReadOnly}}
	if len(repositories) > 0 {
		s.repository = repositories[0]
	}
	return s
}

// Resume is called only after the desktop event manager is ready.
func (s *Service) Resume() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	data, err := s.readPrivate(filepath.Join(s.dir, "connection.json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		s.lastError = "configuration_unavailable"
		return err
	}
	var config Config
	if err = jsoncodec.Unmarshal(data, &config); err != nil {
		s.lastError = "invalid_configuration"
		return err
	}
	if !validMode(config.Mode) {
		config.Mode = ReadOnly
	}
	if config.Port < 0 || config.Port > 65535 || (config.Token != "" && (len(config.Token) != 64 || uuid.Validate(config.InstanceID) != nil)) {
		s.lastError = "invalid_configuration"
		return fmt.Errorf("invalid agent configuration")
	}
	s.config = config
	if !config.Enabled {
		return nil
	}
	return s.startLocked(config)
}

// Enable retains the combined behavior for existing callers of the legacy ABI.
func (s *Service) Enable(mode string) (Status, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !validMode(mode) {
		return s.statusLocked(), fmt.Errorf("invalid agent permission")
	}
	if s.server != nil && s.config.Token != "" && s.config.Mode == mode && !s.restoreRevoked.Load() {
		return s.statusLocked(), nil
	}
	next, err := credentials(s.config, mode)
	if err == nil {
		next.Enabled = true
		if s.server == nil {
			err = s.startLocked(next)
		} else {
			err = s.updateAuthorizationLocked(next)
		}
	}
	return s.statusLocked(), err
}

// Disable retains the combined behavior for existing callers of the legacy ABI.
func (s *Service) Disable() (Status, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	next := s.config
	next.Enabled, next.Token = false, ""
	err := s.saveLocked(next)
	if err == nil {
		s.closeLocked()
	}
	return s.statusLocked(), err
}

func (s *Service) SetEnabled(enabled bool) (Status, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	next := s.config
	next.Enabled = enabled
	var err error
	switch {
	case enabled && s.restoreRevoked.Load():
		err = fmt.Errorf("agent authorization was revoked for restore")
	case enabled && s.server == nil:
		err = s.startLocked(next)
	case !enabled:
		err = s.saveLocked(next)
		if err == nil {
			s.closeLocked()
		}
	}
	return s.statusLocked(), err
}

func (s *Service) IssueAuthorization(mode string) (Status, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	next, err := credentials(s.config, mode)
	if err == nil {
		err = s.updateAuthorizationLocked(next)
	}
	return s.statusLocked(), err
}

func (s *Service) SetPermission(mode string) (Status, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !validMode(mode) || s.config.Token == "" {
		return s.statusLocked(), fmt.Errorf("invalid agent authorization or permission")
	}
	next := s.config
	next.Mode = mode
	var err error
	if next.Mode != s.config.Mode {
		err = s.updateAuthorizationLocked(next)
	}
	return s.statusLocked(), err
}

func (s *Service) RevokeAuthorization() (Status, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	next := s.config
	next.Token = ""
	err := s.updateAuthorizationLocked(next)
	return s.statusLocked(), err
}

func credentials(next Config, mode string) (Config, error) {
	if !validMode(mode) {
		return Config{}, fmt.Errorf("invalid agent permission")
	}
	token := make([]byte, 32)
	if _, err := rand.Read(token); err != nil {
		return Config{}, err
	}
	next.Token = hex.EncodeToString(token)
	if next.InstanceID == "" {
		next.InstanceID = uuid.NewString()
	}
	next.Mode = mode
	return next, nil
}

func (s *Service) saveLocked(next Config) error {
	if s.app == nil {
		return fmt.Errorf("database unavailable")
	}
	// The host holds mu. Release the app permit before draining operationMu
	// or closing the listener, since an admitted request may need the permit.
	return s.app.WithPrivateConfiguration(context.Background(), func(context.Context) error {
		return s.persistConnectionLocked(next)
	})
}

func (s *Service) persistConnectionLocked(next Config) error {
	newAuthorization := next.Token != "" && next.Token != s.config.Token
	if s.restoreRevoked.Load() && next.Token != "" && !newAuthorization {
		return fmt.Errorf("agent authorization was revoked for restore")
	}
	if err := s.writePrivate(filepath.Join(s.dir, "connection.json"), next); err != nil {
		s.lastError = "configuration_unavailable"
		return err
	}
	s.config = next
	if newAuthorization {
		s.restoreRevoked.Store(false)
	}
	if s.server != nil || !next.Enabled || s.lastError == "configuration_unavailable" || s.lastError == "invalid_configuration" {
		s.lastError = ""
	}
	return nil
}

func (s *Service) updateAuthorizationLocked(next Config) error {
	if err := s.saveLocked(next); err != nil {
		return err
	}
	if s.handler != nil {
		// Fence requests with the previous grant, including writes waiting for
		// operationMu, and drain writes already admitted before reporting success.
		s.contexts.revoke()
		s.reads.revoke()
		s.operationMu.Lock()
		defer s.operationMu.Unlock()
		s.installHandlerLocked()
	}
	return nil
}

type requestGenerationKey struct{}

func (s *Service) installHandlerLocked() {
	var handler http.Handler = http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		http.Error(w, "unauthorized", http.StatusUnauthorized)
	})
	if s.config.Token != "" {
		s.contextGeneration = s.contexts.activate()
		s.reads.activate(s.contextGeneration)
		generation := s.contextGeneration
		tools := s.buildToolSet(s.config.Mode, true)
		server := tools.server
		// AddReceivingMiddleware wraps left-to-right as outer-to-inner, so
		// trackRequests fences generation/close first, structuredRecovery
		// attaches _meta recovery hints to all tool errors (including schema
		// validation failures), and writeSchemaErrors validates before dispatch.
		server.AddReceivingMiddleware(
			s.trackRequests(generation),
			structuredRecovery(),
			writeSchemaErrors(tools),
		)
		stream := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true})
		bounded := financialContextEnvelope(stream, tools.readResponseTools())
		handler = protect(s.endpoint, s.config.Token, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if s.restoreRevoked.Load() || !s.contexts.active(generation) {
				http.Error(w, "connection revoked", http.StatusUnauthorized)
				return
			}
			bounded.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), requestGenerationKey{}, generation)))
		}))
	}
	s.handler.Store(&handler)
}

func (s *Service) startLocked(next Config) error {
	if s.app == nil {
		s.lastError = "database_unavailable"
		return fmt.Errorf("database unavailable")
	}
	listener, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", next.Port))
	if err != nil {
		s.lastError = "port_unavailable"
		return err
	}
	next.Port = listener.Addr().(*net.TCPAddr).Port
	if err := s.saveLocked(next); err != nil {
		_ = listener.Close()
		return err
	}
	s.endpoint = "http://" + listener.Addr().String() + "/mcp"
	s.handler = &atomic.Pointer[http.Handler]{}
	s.installHandlerLocked()
	dispatch := s.handler
	httpServer := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		(*dispatch.Load()).ServeHTTP(w, r)
	}), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 30 * time.Second, WriteTimeout: 60 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10}
	s.server = httpServer
	s.listener = listener
	s.lastError = ""
	go func() {
		err := httpServer.Serve(listener)
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			s.mu.Lock()
			if s.server == httpServer {
				s.closeLocked()
				s.lastError = "server_stopped"
			}
			s.mu.Unlock()
		}
	}()
	return nil
}

// Track the SDK method handler itself. Disconnecting HTTP does not guarantee
// that an already dispatched tool has returned from its database call.
func (s *Service) trackRequests(generation uint64) mcp.Middleware {
	return func(next mcp.MethodHandler) mcp.MethodHandler {
		return func(ctx context.Context, method string, request mcp.Request) (mcp.Result, error) {
			s.requestMu.RLock()
			defer s.requestMu.RUnlock()
			if !s.contexts.active(generation) {
				return nil, fail("unauthorized", "connection authorization changed")
			}
			return next(ctx, method, request)
		}
	}
}

// Close stops the listener and waits for its admitted tools before the host
// closes the ledger. Handlers release the read lock without the lifecycle lock.
func (s *Service) Close() {
	s.mu.Lock()
	s.closeLocked()
	s.mu.Unlock()
	s.requestMu.Lock()
	s.requestMu.Unlock()
}
func (s *Service) closeLocked() {
	s.contexts.revoke()
	if s.reads != nil {
		s.reads.revoke()
	}
	// Close can race the Serve goroutine before net/http has registered its
	// listener. Own and close it explicitly to make immediate restarts reliable.
	if s.listener != nil {
		_ = s.listener.Close()
		s.listener = nil
	}
	if s.server != nil {
		_ = s.server.Close()
		s.server = nil
	}
	// Drain any write that started before revocation before returning.
	s.operationMu.Lock()
	s.operationMu.Unlock()
	s.endpoint = ""
	s.handler = nil
}
func (s *Service) Status() Status { s.mu.Lock(); defer s.mu.Unlock(); return s.statusLocked() }
func (s *Service) statusLocked() Status {
	authorized := s.config.Token != "" && !s.restoreRevoked.Load()
	return Status{Enabled: s.config.Enabled, Authorized: authorized, ConfigurationAvailable: authorized && s.config.Port != 0,
		Running: s.server != nil && !s.restoreRevoked.Load(), Mode: s.config.Mode, Endpoint: s.endpoint,
		InstanceID: s.config.InstanceID, Error: s.lastError}
}
func (s *Service) Connection() (Connection, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.config.Token == "" || s.config.Port == 0 || s.restoreRevoked.Load() {
		return Connection{}, fmt.Errorf("agent connection configuration is unavailable")
	}
	endpoint := fmt.Sprintf("http://127.0.0.1:%d/mcp", s.config.Port)
	value := map[string]any{"mcpServers": map[string]any{serverName: map[string]any{"url": endpoint, "headers": map[string]string{"Authorization": "Bearer " + s.config.Token}}}}
	data, err := jsoncodec.MarshalIndent(value, "", "  ")
	return Connection{Endpoint: endpoint, Token: s.config.Token, JSON: string(data)}, err
}

func protect(endpoint, token string, next http.Handler) http.Handler {
	expected, _ := url.Parse(endpoint)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		if r.URL.Path != "/mcp" {
			http.NotFound(w, r)
			return
		}
		if r.Host != expected.Host {
			http.Error(w, "invalid host", http.StatusForbidden)
			return
		}
		if origin := r.Header.Get("Origin"); origin != "" && origin != expected.Scheme+"://"+expected.Host {
			http.Error(w, "invalid origin", http.StatusForbidden)
			return
		}
		if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+token)) != 1 {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
		defer cancel()
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}
func writePrivateJSON(path string, value any) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	data, err := jsoncodec.Marshal(value)
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".agent-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(data)
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err = os.Rename(f.Name(), path); err != nil {
		return err
	}
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}

// SetReconciliationChanged installs a session-only notification. It deliberately
// does not reuse the broad financial invalidation event for attestations.
func (s *Service) SetReconciliationChanged(fn func()) {
	s.reconciliationChangedMu.Lock()
	s.reconciliationChanged = fn
	s.reconciliationChangedMu.Unlock()
}
func (s *Service) notifyChanged(tool string) {
	if tool == "commit_reconciliation_session" { // receipt label of the session plan kind
		s.reconciliationChangedMu.RLock()
		fn := s.reconciliationChanged
		s.reconciliationChangedMu.RUnlock()
		if fn != nil {
			fn()
		}
		return
	}
	if s.changed != nil {
		s.changed()
	}
}
