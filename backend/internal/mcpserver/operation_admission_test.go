package mcpserver

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
	"github.com/google/uuid"
)

func TestMCPExclusiveRejectsNewWritesWithoutConsumingOperationID(t *testing.T) {
	s, app, changes, _ := wealthReportMCPFixture(t)
	ctx := t.Context()
	id, planID := uuid.NewString(), uuid.NewString()
	calls := 0
	create := func() (any, error) {
		return s.execute(ctx, id, "create_member", "Bob", func(ctx context.Context) (any, error) {
			calls++
			return app.CreateMember(ctx, "Bob")
		})
	}
	// Use an independent request context. An exclusive owner's context
	// deliberately authorizes its own nested operations.
	for _, kind := range []application.ExclusiveKind{application.ExclusiveBackup, application.ExclusiveRestore} {
		err := app.WithExclusive(ctx, kind, func(context.Context) error {
			if _, err := create(); err == nil || safeError(err).Code != "backup_restore_busy" {
				t.Fatalf("%s: create error = %v", kind, err)
			}
			if err := s.savePreviewPlan(ctx, planID, changePlan{ID: planID}); err == nil || safeError(err).Code != "backup_restore_busy" {
				t.Fatalf("%s: plan error = %v", kind, err)
			}
			if _, err := s.IssueAuthorization(ReadOnly); err == nil || safeError(err).Code != "backup_restore_busy" {
				t.Fatalf("%s: configuration error = %v", kind, err)
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	for _, key := range []string{settings.MCPOperationKeyPrefix + id, settings.MCPPlanKeyPrefix + planID, settings.MCPConnectionKey} {
		if _, found, err := s.repository.LoadConfiguration(key); err != nil || found {
			t.Fatalf("rejected request saved %s: found=%v err=%v", key, found, err)
		}
	}
	if calls != 0 || changes.Load() != 0 || s.lastPrunedUnix.Load() != 0 {
		t.Fatal("rejected request executed, notified or pruned state")
	}
	first, err := create()
	if err != nil {
		t.Fatal(err)
	}
	s.lastPrunedUnix.Store(0)
	err = app.WithExclusive(ctx, application.ExclusiveBackup, func(context.Context) error {
		replay, err := create()
		if err != nil || replay.(Operation).CreatedAt != first.(Operation).CreatedAt {
			t.Fatalf("completed receipt was not replayed: %v", err)
		}
		return nil
	})
	if err != nil || calls != 1 || changes.Load() != 1 || s.lastPrunedUnix.Load() != 0 {
		t.Fatalf("replay performed work: calls=%d changes=%d err=%v", calls, changes.Load(), err)
	}
}

func TestMCPCancellationDuringLookupDoesNotCreatePending(t *testing.T) {
	s, _, _, _ := wealthReportMCPFixture(t)
	store := &blockingReceiptStore{
		ConfigurationRepository: s.repository.(*sqlite.ConfigurationRepository),
		id:                      uuid.NewString(), entered: make(chan struct{}), release: make(chan struct{}),
	}
	s.repository = store
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	done := make(chan error, 1)
	go func() {
		_, err := s.execute(ctx, store.id, "create_member", "Bob", func(context.Context) (any, error) {
			return nil, errors.New("unexpected dispatch")
		})
		done <- err
	}()
	<-store.entered
	cancel()
	close(store.release)
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Fatalf("canceled request returned %v", err)
	}
	if _, found, err := store.ConfigurationRepository.LoadConfiguration(settings.MCPOperationKeyPrefix + store.id); err != nil || found {
		t.Fatalf("canceled request consumed an ID: found=%v err=%v", found, err)
	}
}

func TestMCPExclusiveDrainsCanceledOperationThroughFinalReceipt(t *testing.T) {
	for _, kind := range []application.ExclusiveKind{application.ExclusiveBackup, application.ExclusiveRestore} {
		t.Run(string(kind), func(t *testing.T) {
			s, app, changes, _ := wealthReportMCPFixture(t)
			id := uuid.NewString()
			request := context.WithValue(t.Context(), requestGenerationKey{}, s.contexts.activate())
			ctx, cancel := context.WithCancel(request)
			defer cancel()
			posted := make(chan error, 1)
			release := make(chan struct{})
			unblock := sync.OnceFunc(func() { close(release) })
			defer unblock()
			done := make(chan error, 1)
			go func() {
				_, err := s.execute(ctx, id, "create_member", "Bob", func(ctx context.Context) (any, error) {
					member, err := app.CreateMember(ctx, "Bob")
					posted <- err
					<-release
					return member, err
				})
				done <- err
			}()
			select {
			case err := <-posted:
				if err != nil {
					t.Fatal(err)
				}
			case err := <-done:
				t.Fatalf("write ended before posting: %v", err)
			}
			exclusive := make(chan error, 1)
			go func() {
				exclusive <- app.WithExclusive(t.Context(), kind, func(ctx context.Context) error {
					if kind == application.ExclusiveRestore {
						if err := s.RevokeForRestore(ctx); err != nil {
							return err
						}
						s.Close()
					}
					receipt, err := s.GetOperation(id)
					if err != nil || receipt.Status != "succeeded" {
						return fmt.Errorf("exclusive saw incomplete receipt %q: %v", receipt.Status, err)
					}
					return nil
				})
			}()
			// This independent writer cannot enter while the operation is
			// admitted. The waiting exclusive request wakes it with busy.
			err := app.WithPrivateConfiguration(t.Context(), func(context.Context) error { return nil })
			if err == nil || safeError(err).Code != "backup_restore_busy" {
				t.Fatalf("exclusive did not fence new writes: %v", err)
			}
			cancel()
			unblock()
			if err := <-done; err != nil {
				t.Fatal(err)
			}
			if err := <-exclusive; err != nil {
				t.Fatal(err)
			}
			_, err = s.execute(request, id, "create_member", "Bob", func(context.Context) (any, error) {
				t.Fatal("reposted a committed write")
				return nil, nil
			})
			if kind == application.ExclusiveRestore {
				if err == nil || safeError(err).Code != "unauthorized" {
					t.Fatalf("restored session accepted revoked request: %v", err)
				}
			} else if err != nil {
				t.Fatal(err)
			}
			if changes.Load() != 1 {
				t.Fatalf("changes = %d", changes.Load())
			}
		})
	}
}

func TestMCPFailedFinalReceiptPreservesUnknownWithoutReposting(t *testing.T) {
	s, app, changes, _ := wealthReportMCPFixture(t)
	id := uuid.NewString()
	s.repository = &failProductSuccessReceipt{ConfigurationRepository: s.repository, fail: true}
	calls := 0
	for range 2 {
		_, err := s.execute(t.Context(), id, "create_member", "Bob", func(ctx context.Context) (any, error) {
			calls++
			return app.CreateMember(ctx, "Bob")
		})
		if err == nil || safeError(err).Code != "operation_outcome_unknown" {
			t.Fatalf("missing terminal receipt: %v", err)
		}
	}
	if op, err := s.GetOperation(id); err != nil || op.Status != "unknown" || calls != 1 || changes.Load() != 1 {
		t.Fatalf("receipt=%q calls=%d changes=%d err=%v", op.Status, calls, changes.Load(), err)
	}
}

func TestMCPPrivateWritesPreserveReportFreshness(t *testing.T) {
	s, app, _, _ := wealthReportMCPFixture(t)
	const period = "week/2026-07-27/2026-08-02/monday"
	if _, err := app.GenerateWealthReport(t.Context(), period, false); err != nil {
		t.Fatal(err)
	}
	id := uuid.NewString()
	canceled, cancel := context.WithCancel(t.Context())
	cancel()
	if err := s.savePreviewPlan(canceled, id, changePlan{ID: id}); !errors.Is(err, context.Canceled) {
		t.Fatalf("canceled preview: %v", err)
	}
	if _, found, err := s.repository.LoadConfiguration(settings.MCPPlanKeyPrefix + id); err != nil || found {
		t.Fatalf("canceled preview persisted: found=%v err=%v", found, err)
	}
	err := app.WithPrivateConfiguration(t.Context(), func(ctx context.Context) error {
		return s.savePreviewPlan(ctx, id, changePlan{ID: id})
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.execute(t.Context(), uuid.NewString(), "metadata", Empty{}, func(context.Context) (any, error) {
		return "ok", nil
	}); err != nil {
		t.Fatal(err)
	}
	if report, err := app.ReadWealthReport(t.Context(), period, 0); err != nil || report.Stale || report.Version != 1 {
		t.Fatalf("private metadata changed saved report: stale=%v version=%d err=%v", report.Stale, report.Version, err)
	}
}
