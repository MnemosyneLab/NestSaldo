package application

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func drainReports(t *testing.T, sweep *WealthReportSweep) int {
	t.Helper()
	n := 0
	for range 100 {
		published, more, err := sweep.Step(t.Context())
		if err != nil {
			t.Fatal(err)
		}
		if published {
			n++
		}
		if !more {
			return n
		}
	}
	t.Fatal("automatic generation did not become idle")
	return 0
}

func TestWealthReportAutomationCatchUpAndRollover(t *testing.T) {
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	prefs := settings.Default()
	*now = time.Date(2026, 12, 31, 15, 59, 59, 0, time.UTC)
	if drainReports(t, s.NewWealthReportSweep(prefs)) != 0 {
		t.Fatal("default enabled")
	}
	prefs.AutoGenerateReports = true
	sweep := s.NewWealthReportSweep(prefs)
	if ok, more, err := sweep.Step(ctx); !ok || !more || err != nil {
		t.Fatal("expected a single bounded step", ok, more, err)
	}
	repo, _ := s.reportArchive()
	archived, err := repo.ListWealthReports(ctx)
	if err != nil || len(archived) != 1 {
		t.Fatal("startup published more than one report", err)
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if ok, _, err := sweep.Step(cancelled); ok || !errors.Is(err, context.Canceled) {
		t.Fatal("cancelled step published", err)
	}

	// Start over with no cursor. Compare every window against the calendar the UI sees.
	sweep = s.NewWealthReportSweep(prefs)
	missing := drainReports(t, sweep)
	check := func() int {
		t.Helper()
		list, err := s.ListWealthReports(ctx, prefs.WeekStart)
		if err != nil {
			t.Fatal(err)
		}
		count := 0
		for _, row := range list.Rows {
			if !row.Period.Preview && row.Period.Available {
				if row.Version != 1 || row.Stale {
					t.Fatalf("missed or duplicated %+v", row)
				}
				count++
			} else if row.Version != 0 {
				t.Fatal("preview archived", row.Period)
			}
		}
		return count
	}
	if got := check(); got != missing+1 || got < 25 {
		t.Fatal("incomplete catch-up", got, missing)
	}
	*now = now.Add(time.Second)
	if n := drainReports(t, sweep); n != 3 {
		t.Fatal("expected December, Q4 and year at Singapore midnight", n)
	}
	check()
	if drainReports(t, sweep) != 0 || drainReports(t, s.NewWealthReportSweep(prefs)) != 0 {
		t.Fatal("reopened or idle sweep resubmitted fresh reports")
	}
	*now = now.AddDate(0, 0, -1)
	if drainReports(t, sweep) != 0 {
		t.Fatal("clock rollback regenerated an open period")
	}
	check()
}

func TestWealthReportAutomationIndependentSettingsAndBackfill(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100").Account
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	store := settings.NewStore(filepath.Join(t.TempDir(), "prefs.json"))
	if err := store.Attach(sqlite.NewConfigurationRepository(db)); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 10, 2, 9, 0, 0, 0, time.UTC)
	const sunday = "week/2026-09-06/2026-09-12/sunday"
	publishFreshnessReport(t, s, freshnessAugust, 1, "100")
	old := publishFreshnessReport(t, s, freshnessSeptember, 1, "100")
	publishFreshnessReport(t, s, sunday, 1, "100")
	post := func(amount string) {
		t.Helper()
		_, err := s.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: bank.HouseholdID, AccountID: bank.ID, Amount: mustMoney(t, amount, "CNY"), Reason: domain.ReasonIncome, EffectiveAt: time.Date(2026, 8, 31, 16, 0, 0, 0, time.UTC)})
		if err != nil {
			t.Fatal(err)
		}
	}
	post("12.34")
	prefs, err := store.Load()
	if err != nil || prefs.AutoUpdateReports || prefs.AutoGenerateReports {
		t.Fatal(err)
	}
	prefs.AutoUpdateReports = true
	if err := store.Save(prefs); err != nil {
		t.Fatal(err)
	}
	requireReportFreshness(t, s, wantReportFreshness{id: freshnessAugust}, wantReportFreshness{freshnessSeptember, "2026-09-01", "activity"}, wantReportFreshness{sunday, "2026-09-01", "activity"})
	update := s.NewWealthReportSweep(prefs)
	if n := drainReports(t, update); n != 2 {
		t.Fatal("update-only should include the saved Sunday week and September", n)
	}
	repo, _ := s.reportArchive()
	if rows, err := repo.ListWealthReports(ctx); err != nil || len(rows) != 3 {
		t.Fatal("update created missing reports", err)
	}
	prior, err := s.ReadWealthReport(ctx, freshnessSeptember, 1)
	if err != nil || !reflect.DeepEqual(old.WealthReportContent, prior.WealthReportContent) {
		t.Fatal("original version lost", err)
	}
	latest, err := s.ReadWealthReport(ctx, freshnessSeptember, 0)
	if err != nil || latest.Version != 2 || latest.Balances.Household.Closing.NetWorth.Amount != "112.34" {
		t.Fatal("wrong new version", err)
	}

	// An unknown impact needs verification, even if none of the facts changed.
	if err := sqlite.NewConfigurationRepository(db).SaveConfiguration("synthetic", []byte("{}")); err != nil {
		t.Fatal(err)
	}
	if n := drainReports(t, update); n != 3 {
		t.Fatal("same-session change not discovered", n)
	}
	verified, err := s.ReadWealthReport(ctx, freshnessSeptember, 0)
	if err != nil || verified.Stale || verified.Version != 2 || !reflect.DeepEqual(verified.Versions, []int{2, 1}) {
		t.Fatal("verification added a version", err)
	}

	prefs.AutoUpdateReports, prefs.AutoGenerateReports = false, true
	if err := store.Save(prefs); err != nil {
		t.Fatal(err)
	}
	post("1")
	create := s.NewWealthReportSweep(prefs)
	if drainReports(t, create) == 0 {
		t.Fatal("missing periods skipped")
	}
	requireReportFreshness(t, s, wantReportFreshness{id: freshnessAugust}, wantReportFreshness{freshnessSeptember, "2026-09-01", "activity"})
	for _, row := range mustReportRows(t, s) {
		if row.Period.WeekStart == "sunday" && row.Period.ID != sunday {
			t.Fatal("created a week under the old rule")
		}
	}
	publishFreshnessReport(t, s, freshnessSeptember, 3, "113.34")
}

func mustReportRows(t *testing.T, s *Service) []WealthReportRow {
	t.Helper()
	list, err := s.ListWealthReports(t.Context(), "monday")
	if err != nil {
		t.Fatal(err)
	}
	return list.Rows
}

func TestWealthReportAutomationPublicationFailureAndRetry(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 10, 1, 0, 0, 0, time.UTC)
	prefs := settings.Default()
	prefs.AutoGenerateReports = true
	sweep := s.NewWealthReportSweep(prefs)
	_, err := db.SQL.Exec(`CREATE TRIGGER reject_index BEFORE INSERT ON app_configuration
        WHEN NEW.key GLOB 'wealth.report.v1.index.*' BEGIN SELECT RAISE(ABORT,'synthetic failure'); END`)
	if err != nil {
		t.Fatal(err)
	}
	if ok, more, err := sweep.Step(ctx); ok || !more || err == nil {
		t.Fatal("publication should fail atomically", err)
	}
	var count int
	if err := db.SQL.QueryRow("SELECT count(*) FROM app_configuration WHERE key GLOB 'wealth.report.v1.*'").Scan(&count); err != nil || count != 0 {
		t.Fatal("partial archive", count, err)
	}
	if _, err := db.SQL.Exec("DROP TRIGGER reject_index"); err != nil {
		t.Fatal(err)
	}
	if drainReports(t, sweep) != 1 || drainReports(t, sweep) != 1 || drainReports(t, sweep) != 0 {
		t.Fatal("failed period blocked or duplicated a later publication")
	}
}

// Simulate an independent writer at the last possible instant before commit.
type reportInterleaving struct {
	*sqlite.Repository
	beforePublish func() error
	attempts      int
}

func (r *reportInterleaving) PublishWealthReport(ctx context.Context, c domain.WealthReportCandidate) (domain.WealthReportRecord, error) {
	r.attempts++
	if r.attempts == 1 {
		if err := r.beforePublish(); err != nil {
			return domain.WealthReportRecord{}, err
		}
	}
	return r.Repository.PublishWealthReport(ctx, c)
}

func TestWealthReportAutomationSourceAndManualRace(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 3, 1, 0, 0, 0, time.UTC)
	repo := &reportInterleaving{Repository: sqlite.NewRepository(db), beforePublish: func() error {
		_, err := db.SQL.Exec("UPDATE households SET name='Changed during calculation'")
		return err
	}}
	s.repository = repo
	prefs := settings.Default()
	prefs.AutoGenerateReports, prefs.AutoUpdateReports = true, true
	const id = "week/2026-07-27/2026-08-02/monday"
	done := make(chan error, 1)
	go func() { _, err := s.GenerateWealthReport(ctx, id, false); done <- err }()
	sweep := s.NewWealthReportSweep(prefs)
	drainReports(t, sweep)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if drainReports(t, sweep) != 0 || repo.attempts < 2 {
		t.Fatal("source conflict not retried")
	}
	got, err := s.ReadWealthReport(ctx, id, 0)
	if err != nil || got.Version != 1 || got.Stale || got.HouseholdName != "Changed during calculation" {
		t.Fatal("published stale or duplicate results", err, got.Version, got.HouseholdName)
	}
}

func TestWealthReportAutomationWindowCoverage(t *testing.T) {
	// Ten years, including the skipped day in Apia and multiple cross-year
	// weeks. Compare both rules against the same full calendar as the list.
	c := testReportCalendar(t, "Pacific/Apia", "2009-12-26T12:00:00Z", "2020-01-01T01:00:00Z")
	want := map[string]WealthReportPeriod{}
	for _, rule := range []string{settings.WeekStartMonday, settings.WeekStartSunday} {
		periods, err := c.periods(rule)
		if err != nil {
			t.Fatal(err)
		}
		for _, p := range periods {
			if p.Available && !p.Preview {
				want[p.ID] = p
			}
		}
	}
	for end := c.LastClosedDate; end != ""; {
		page, next, err := c.closedWindow(end, settings.WeekStartSunday, true)
		if err != nil || next >= end || len(page) > 33 {
			t.Fatal("invalid bounded window", len(page), end, next, err)
		}
		for _, p := range page {
			if p != want[p.ID] {
				t.Fatal("duplicate or inconsistent period", p)
			}
			delete(want, p.ID)
		}
		end = next
	}
	if len(want) > 0 {
		t.Fatal("missed periods", len(want))
	}
}

func TestWealthReportAutomationBackfillDuringCatchUp(t *testing.T) {
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100").Account
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 10, 1, 0, 0, 0, time.UTC)
	prefs := settings.Default()
	prefs.AutoGenerateReports, prefs.AutoUpdateReports = true, true
	sweep := s.NewWealthReportSweep(prefs)
	if ok, more, err := sweep.Step(ctx); !ok || !more || err != nil {
		t.Fatal("expected newest week", err)
	}
	_, err := s.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: bank.HouseholdID, AccountID: bank.ID, Amount: mustMoney(t, "25", "CNY"),
		Reason: domain.ReasonIncome, EffectiveAt: time.Date(2026, 8, 2, 10, 0, 0, 0, time.UTC),
	})
	if err != nil {
		t.Fatal(err)
	}
	if n := drainReports(t, sweep); n != 1 {
		t.Fatal("must finish the earlier week before revisiting the newer one", n)
	}
	const earlier = "week/2026-07-27/2026-08-02/monday"
	const later = "week/2026-08-03/2026-08-09/monday"
	requireReportFreshness(t, s, wantReportFreshness{id: earlier}, wantReportFreshness{later, "2026-08-02", "activity"})
	if n := drainReports(t, sweep); n != 1 {
		t.Fatal("missed a change during catch-up", n)
	}
	for id, version := range map[string]int{earlier: 1, later: 2} {
		got, err := s.ReadWealthReport(ctx, id, 0)
		if err != nil || got.Stale || got.Version != version || got.Balances.Household.Closing.NetWorth.Amount != "125" {
			t.Fatal(id, err, got.Version)
		}
	}
}

func TestWealthReportAutomationInterruptedUpdate(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 9, 2, 1, 0, 0, 0, time.UTC)
	store := settings.NewStore(filepath.Join(t.TempDir(), "settings.json"))
	if err := store.Attach(sqlite.NewConfigurationRepository(db)); err != nil {
		t.Fatal(err)
	}
	old := publishFreshnessReport(t, s, freshnessAugust, 1, "100")
	prefs, err := store.Load()
	if err != nil {
		t.Fatal(err)
	}
	// A mixed edit must not fold a valuation preference into a scheduling write.
	prefs.AutoUpdateReports, prefs.QuoteCacheTTL = true, settings.QuoteCacheTTL1h
	if err := store.Save(prefs); err != nil {
		t.Fatal(err)
	}
	requireReportFreshness(t, s, wantReportFreshness{freshnessAugust, "", "unverified"})
	if _, err := db.SQL.Exec("UPDATE households SET name='New name'"); err != nil {
		t.Fatal(err)
	}

	interrupted, cancel := context.WithCancel(ctx)
	defer cancel()
	s.repository = &reportInterleaving{Repository: sqlite.NewRepository(db), beforePublish: func() error {
		cancel()
		return nil
	}}
	if ok, _, err := s.NewWealthReportSweep(prefs).Step(interrupted); ok || err == nil {
		t.Fatal("interrupted update committed")
	}
	retained, err := s.ReadWealthReport(ctx, freshnessAugust, 0)
	if err != nil || !retained.Stale || retained.Version != 1 || !reflect.DeepEqual(old.WealthReportContent, retained.WealthReportContent) {
		t.Fatal("failed update changed or acknowledged the old report", err)
	}
	if n := drainReports(t, s.NewWealthReportSweep(prefs)); n != 1 {
		t.Fatal("missing retry", n)
	}
	latest, err := s.ReadWealthReport(ctx, freshnessAugust, 0)
	if err != nil || latest.Stale || latest.HouseholdName != "New name" || !reflect.DeepEqual(latest.Versions, []int{2, 1}) {
		t.Fatal("retry did not preserve the original version", err)
	}
}

// Pause the automatic reader after the cold snapshot batch is captured.
// A foreground backfill now conflicts with that batch's input generation.
type reportSnapshotHook struct {
	*sqlite.Repository
	onRead func(context.Context)
}

func (r *reportSnapshotHook) LoadHistoricalSnapshotBatch(ctx context.Context, household domain.HouseholdID, cutoff time.Time) (domain.HistoricalSnapshotBatch, error) {
	batch, err := r.Repository.LoadHistoricalSnapshotBatch(ctx, household, cutoff)
	if hook := r.onRead; hook != nil && err == nil {
		r.onRead = nil
		hook(ctx)
	}
	return batch, err
}

func TestWealthReportAutomationYieldsToManualPublication(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100").Account
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 3, 1, 0, 0, 0, time.UTC)
	const id = "week/2026-07-27/2026-08-02/monday"
	repo := &reportSnapshotHook{Repository: sqlite.NewRepository(db)}
	s = NewService(repo)
	s.setClock(func() time.Time { return *now })
	prefs := settings.Default()
	prefs.AutoGenerateReports = true
	repo.onRead = func(readCtx context.Context) {
		if permitFrom(readCtx) != nil {
			t.Fatal("background calculation still owns the gate")
		}
		if _, err := s.GenerateWealthReport(ctx, id, false); err != nil {
			t.Fatal(err)
		}
		_, err := s.RecordChange(ctx, domain.MoneyAddedInput{
			HouseholdID: bank.HouseholdID, AccountID: bank.ID, Amount: mustMoney(t, "25", "CNY"),
			Reason: domain.ReasonIncome, EffectiveAt: time.Date(2026, 8, 2, 10, 0, 0, 0, time.UTC),
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	if n := drainReports(t, s.NewWealthReportSweep(prefs)); n != 0 || repo.onRead != nil {
		t.Fatal("creation-only worker overwrote a manual publication")
	}
	got, err := s.ReadWealthReport(ctx, id, 0)
	if err != nil || !got.Stale || got.Version != 1 || got.Balances.Household.Closing.NetWorth.Amount != "100" {
		t.Fatal("manual version lost", err)
	}
	if err := s.ensureClosedDaySnapshots(ctx, "2026-08-01", "2026-08-02"); err != nil {
		t.Fatal(err)
	}
	token := s.WorkspaceVersion()
	prefs.AutoUpdateReports = true
	sweep := s.NewWealthReportSweep(prefs)
	if drainReports(t, sweep) != 1 || drainReports(t, sweep) != 0 || token != s.WorkspaceVersion() {
		t.Fatal("archive-only work invalidated preview or repeated publication")
	}
	got, err = s.ReadWealthReport(ctx, id, 0)
	if err != nil || got.Stale || got.Version != 2 || got.Balances.Household.Closing.NetWorth.Amount != "125" {
		t.Fatal("wrong backfill", err)
	}
}

type countingIndexRepo struct {
	*sqlite.Repository
	indexCalls int
}

func (r *countingIndexRepo) WealthReportIndexes(ctx context.Context, keys []string) (map[string]domain.WealthReportRecord, error) {
	r.indexCalls++
	return r.Repository.WealthReportIndexes(ctx, keys)
}

func TestWealthReportSweepCachesWindowIndexesAndDefaultsWeekStart(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 9, 15, 1, 0, 0, 0, time.UTC)
	repo := &countingIndexRepo{Repository: sqlite.NewRepository(db)}
	s = NewService(repo)
	s.setClock(func() time.Time { return *now })
	prefs := settings.Default()
	prefs.WeekStart = ""
	prefs.AutoGenerateReports = true
	sweep := s.NewWealthReportSweep(prefs)
	if sweep.weekStart != settings.WeekStartMonday {
		t.Fatalf("empty weekStart defaulted to %q, want %q", sweep.weekStart, settings.WeekStartMonday)
	}
	published := drainReports(t, sweep)
	if published < 5 {
		t.Fatalf("expected multiple closed periods in single window, got %d", published)
	}
	// One initial window read + one commit-time single-key recheck per published period.
	wantCalls := 1 + published
	if repo.indexCalls != wantCalls {
		t.Fatalf("WealthReportIndexes called %d times, want %d (1 window batch + %d commit checks)", repo.indexCalls, wantCalls, published)
	}
}

type permanentFailPublishRepo struct {
	*sqlite.Repository
	failKey  string
	attempts int
}

func (r *permanentFailPublishRepo) PublishWealthReport(ctx context.Context, c domain.WealthReportCandidate) (domain.WealthReportRecord, error) {
	if c.Key == r.failKey {
		r.attempts++
		return domain.WealthReportRecord{}, &domain.Error{Code: domain.ErrIntegrity, Field: "report", Message: "permanent synthetic integrity error"}
	}
	return r.Repository.PublishWealthReport(ctx, c)
}

func TestWealthReportSweepPermanentErrorDoesNotSpin(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 10, 1, 0, 0, 0, time.UTC)
	const newer = "week/2026-08-03/2026-08-09/monday"
	repo := &permanentFailPublishRepo{Repository: sqlite.NewRepository(db), failKey: newer}
	s = NewService(repo)
	s.setClock(func() time.Time { return *now })
	prefs := settings.Default()
	prefs.AutoGenerateReports = true
	sweep := s.NewWealthReportSweep(prefs)
	// First step hits the permanent integrity error on the newer period.
	if published, more, err := sweep.Step(ctx); published || !more || err == nil || sweep.LastPeriod() != newer {
		t.Fatalf("expected permanent error on %s, got published=%t more=%t err=%v last=%q", newer, published, more, err, sweep.LastPeriod())
	}
	// Second step publishes the earlier period and finishes the pass without setting DeferredRetry or resetting today.
	if published, more, err := sweep.Step(ctx); !published || more || err != nil || sweep.DeferredRetry() {
		t.Fatalf("expected clean finish on remaining period, got published=%t more=%t err=%v deferred=%t", published, more, err, sweep.DeferredRetry())
	}
	// Subsequent idle ticks with unchanged source must NOT retry the permanent failure.
	for range 3 {
		if published, more, err := sweep.Step(ctx); published || more || err != nil {
			t.Fatalf("sweep spun on permanent error: published=%t more=%t err=%v", published, more, err)
		}
	}
	if repo.attempts != 1 {
		t.Fatalf("permanent error retried %d times without source change", repo.attempts)
	}
	// Once the ledger source changes, even in create-only mode the sweep retries.
	repo.failKey = ""
	if _, err := db.SQL.ExecContext(ctx, "UPDATE households SET name='Repaired'"); err != nil {
		t.Fatal(err)
	}
	if n := drainReports(t, sweep); n != 1 {
		t.Fatalf("expected retry after source change, published %d", n)
	}
}

type countingBackupRuntime struct {
	BackupRuntime
	verifyCalls  int
	inspectCalls int
}

func (r *countingBackupRuntime) VerifyExtracted(ctx context.Context, sqlitePath string) error {
	r.verifyCalls++
	return r.BackupRuntime.VerifyExtracted(ctx, sqlitePath)
}

func (r *countingBackupRuntime) InspectDatabase(ctx context.Context, sqlitePath string) (HouseholdPreview, EntityCounts, error) {
	r.inspectCalls++
	return r.BackupRuntime.InspectDatabase(ctx, sqlitePath)
}

type stubBackupRuntime struct {
	BackupRuntime
	pkg BackupPackage
}

func (s *stubBackupRuntime) FileExt() string          { return BackupFileExt }
func (s *stubBackupRuntime) MaxPackageBytes() int64   { return 1 << 20 }
func (s *stubBackupRuntime) ReadPackage(string) (BackupPackage, error) { return s.pkg, nil }
func (s *stubBackupRuntime) ExtractDatabase(BackupPackage, string) error { return nil }
func (s *stubBackupRuntime) WritePackage(string, BackupPackage, os.FileInfo) error { return nil }
func (s *stubBackupRuntime) VerifyExtracted(context.Context, string) error { return nil }
func (s *stubBackupRuntime) InspectDatabase(context.Context, string) (HouseholdPreview, EntityCounts, error) {
	return HouseholdPreview{Name: "Synthetic", BaseCurrency: "CNY"}, EntityCounts{Households: 1}, nil
}

func TestRecoveryInspectBackupVerifiesOnce(t *testing.T) {
	rt := &countingBackupRuntime{
		BackupRuntime: &stubBackupRuntime{pkg: BackupPackage{Database: []byte("stub"), Settings: []byte(`{"schema_version":2}`)}},
	}
	recovery := NewRecovery(filepath.Join(t.TempDir(), "live.sqlite3"), rt, nil)
	defer recovery.Shutdown()
	preview, err := recovery.InspectBackup(t.Context(), "backup.nestsaldo-backup")
	if err != nil {
		t.Fatal(err)
	}
	if preview.BackupHousehold != "Synthetic" {
		t.Fatalf("unexpected preview: %+v", preview)
	}
	if rt.verifyCalls != 0 || rt.inspectCalls != 1 {
		t.Fatalf("expected single verified InspectDatabase call and 0 redundant VerifyExtracted calls, got verify=%d inspect=%d", rt.verifyCalls, rt.inspectCalls)
	}
}

type tornReadReportRepo struct {
	*sqlite.Repository
	mutateOnce func() error
	injected   bool
}

func (r *tornReadReportRepo) ListDailyValuationSnapshots(ctx context.Context, household domain.HouseholdID, from, to time.Time) ([]domain.DailyValuationSnapshot, error) {
	if !r.injected && r.mutateOnce != nil {
		r.injected = true
		if err := r.mutateOnce(); err != nil {
			return nil, err
		}
		return nil, &domain.Error{Code: domain.ErrIntegrity, Field: "snapshot", Message: "missing report snapshot account"}
	}
	return r.Repository.ListDailyValuationSnapshots(ctx, household, from, to)
}

func TestWealthReportAutomationRetriesTornReadOnConcurrentWrite(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 3, 1, 0, 0, 0, time.UTC)
	repo := &tornReadReportRepo{
		Repository: sqlite.NewRepository(db),
		mutateOnce: func() error {
			_, err := db.SQL.ExecContext(ctx, "UPDATE households SET name = 'Concurrent Update'")
			return err
		},
	}
	s = NewService(repo)
	s.setClock(func() time.Time { return *now })
	prefs := settings.Default()
	prefs.AutoGenerateReports = true
	sweep := s.NewWealthReportSweep(prefs)
	published, _, err := sweep.Step(ctx)
	if err != nil || !published {
		t.Fatalf("torn read during concurrent write should retry and publish, got published=%t err=%v", published, err)
	}
	got, err := s.ReadWealthReport(ctx, "week/2026-07-27/2026-08-02/monday", 0)
	if err != nil || got.Version != 1 || got.HouseholdName != "Concurrent Update" {
		t.Fatalf("unexpected report after retry: %+v, %v", got, err)
	}
}

func TestWealthReportAutomationRescansWhenOriginDateMovesEarlier(t *testing.T) {
	ctx := t.Context()
	s, db, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "100")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 10, 1, 0, 0, 0, time.UTC)
	prefs := settings.Default()
	prefs.AutoGenerateReports = true
	prefs.AutoUpdateReports = false
	sweep := s.NewWealthReportSweep(prefs)
	if n := drainReports(t, sweep); n != 2 {
		t.Fatalf("initial drain published %d, want 2", n)
	}
	// Move history origin earlier by one week on the same civil day, exposing
	// both the earlier July week and the July monthly report.
	if _, err := db.SQL.ExecContext(ctx, "UPDATE history_origins SET started_at = '2026-07-24T00:00:00Z'"); err != nil {
		t.Fatal(err)
	}
	if n := drainReports(t, sweep); n != 2 {
		t.Fatalf("same-day earlier origin rescan published %d, want 2", n)
	}
	for _, id := range []string{"week/2026-07-20/2026-07-26/monday", "month/2026-07-01/2026-07-31/"} {
		got, err := s.ReadWealthReport(ctx, id, 0)
		if err != nil || got.Version != 1 {
			t.Fatalf("newly exposed earlier period %s not generated: %+v, %v", id, got, err)
		}
	}
}
