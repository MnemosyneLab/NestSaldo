package main

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/household"
	settingsapi "github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/settings"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
)

func TestNativeStartupCreateAndReopen(t *testing.T) {
	for _, tc := range []struct {
		name, start string
		existing    bool
	}{
		{name: "absent with local today"},
		{name: "verified empty with earlier date", start: "2000-02-29", existing: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
			var before []byte
			if tc.existing {
				db := newEmptyStartupDB(t, database)
				// Keep a non-WAL mode so the test catches a writable startup probe.
				if _, err := db.SQL.Exec("PRAGMA journal_mode = DELETE"); err != nil {
					t.Fatal(err)
				}
				if err := db.Close(); err != nil {
					t.Fatal(err)
				}
				var err error
				before, err = os.ReadFile(database)
				if err != nil {
					t.Fatal(err)
				}
			}
			const zone = "Pacific/Kiritimati"
			location, err := time.LoadLocation(zone)
			if err != nil {
				t.Fatal(err)
			}
			firstDay := time.Now().In(location).Format(time.DateOnly)
			s, info, err := openStartup(database, preferences, zone)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = s.close() })
			if info.State != "empty" || info.DefaultCurrency != settings.Default().Currency || info.Timezone != zone ||
				(info.HistoryStartDate != firstDay && info.HistoryStartDate != time.Now().In(location).Format(time.DateOnly)) ||
				!slices.Equal(info.SupportedCurrencies, settings.SupportedCurrencies()) ||
				s.db != nil || s.management.app != nil || s.management.mcp != nil {
				t.Fatalf("unexpected empty session or defaults: %+v", info)
			}
			if tc.existing {
				after, err := os.ReadFile(database)
				if err != nil || !bytes.Equal(before, after) {
					t.Fatalf("opening setup changed the original empty database: %v", err)
				}
			} else {
				assertStartupAbsent(t, database)
			}
			assertStartupAbsent(t, preferences)

			request := household.CompleteOnboardingRequest{
				HouseholdName: "  Synthetic family  ", BaseCurrency: " jpy ",
				MemberNames: []string{"First owner", "Second owner"}, HistoryStartDate: tc.start,
			}
			invalid := request
			invalid.MemberNames = []string{"Valid", " "}
			assertStartupError(t, s.management.completeOnboarding(t.Context(), invalid), "validation", "memberNames.1")
			if !tc.existing {
				assertStartupAbsent(t, database)
			}
			assertStartupAbsent(t, preferences)
			if err := s.management.completeOnboarding(t.Context(), request); err != nil {
				t.Fatal(err)
			}
			assertStartupError(t, s.management.completeOnboarding(t.Context(), request), "conflict", "")
			if !s.management.restartRequired {
				t.Fatal("successful create left the empty recovery session active")
			}
			if err := s.close(); err != nil {
				t.Fatal(err)
			}

			reopened, info, err := openStartup(database, preferences, "UTC")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = reopened.close() })
			if info.State != "ready" || reopened.management.app == nil || reopened.management.mcp == nil {
				t.Fatalf("unexpected reopened state: %+v", info)
			}
			boot, err := reopened.management.app.Bootstrap(t.Context())
			if err != nil {
				t.Fatal(err)
			}
			if boot.Household == nil || boot.Household.Name != "Synthetic family" || boot.Household.BaseCurrency != "JPY" ||
				len(boot.Members) != 2 || boot.Members[0].Name != "First owner" || boot.Members[1].Name != "Second owner" ||
				len(boot.Groups) != 1 || len(boot.Institutions) != 1 {
				t.Fatalf("unexpected initialized records: %+v", boot)
			}
			origin, err := sqlite.NewRepository(reopened.db).HistoryOrigin(t.Context(), boot.Household.ID)
			if err != nil {
				t.Fatal(err)
			}
			if origin == nil || origin.Timezone != zone {
				t.Fatalf("unexpected history origin: %+v", origin)
			}
			day := origin.StartedAt.In(location).Format(time.DateOnly)
			if tc.start != "" && day != tc.start || tc.start == "" && day != firstDay && day != time.Now().In(location).Format(time.DateOnly) {
				t.Fatalf("unexpected ledger-local start: %q", day)
			}
			if _, err := os.Stat(preferences); err != nil {
				t.Fatalf("startup did not materialize preferences beside the ledger: %v", err)
			}
		})
	}
}

func TestNativeOnboardingTimeZoneOverrideAndLegacyPreferences(t *testing.T) {
	dir := t.TempDir()
	database := filepath.Join(dir, "ledger.sqlite")
	preferences := filepath.Join(dir, "preferences.json")
	store := settings.NewStore(preferences)
	prefs := settings.Default()
	prefs.Timezone = "America/Los_Angeles"
	if err := store.Save(prefs); err != nil {
		t.Fatal(err)
	}

	empty, info, err := openStartup(database, preferences, "Asia/Shanghai")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = empty.close() })
	if info.Timezone != "Asia/Shanghai" {
		t.Fatalf("setup default = %q, want resolved device zone", info.Timezone)
	}
	request := household.CompleteOnboardingRequest{
		HouseholdName:    "Synthetic explicit time zone",
		BaseCurrency:     "SGD",
		MemberNames:      []string{"Synthetic owner"},
		Timezone:         "Asia/Singapore",
		HistoryStartDate: "2024-02-29",
	}
	if err := empty.management.completeOnboarding(t.Context(), request); err != nil {
		t.Fatal(err)
	}
	if err := empty.close(); err != nil {
		t.Fatal(err)
	}

	reopened, info, err := openStartup(database, preferences, "America/New_York")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = reopened.close() })
	m := reopened.management
	view, err := snapshot(m, settingsapi.NewService(m.store, m.app))
	if err != nil || info.State != "ready" || view.HistoryTimezone != "Asia/Singapore" {
		t.Fatalf("reopened settings: state=%q, ledger zone=%q, err=%v", info.State, view.HistoryTimezone, err)
	}
	origin, err := m.app.HistoryOrigin(t.Context())
	if err != nil || origin == nil || origin.StartedAt.UTC().Format(time.RFC3339) != "2024-02-28T16:00:00Z" {
		t.Fatalf("reopened origin: %+v, %v", origin, err)
	}
}

func TestNativeStartupRejectsAmbiguousFiles(t *testing.T) {
	for _, scenario := range []string{"invalid database", "invalid preferences", "orphan WAL", "no household with stored rows", "database equals preferences", "case-folded path collision", "restore staging equals preferences"} {
		t.Run(scenario, func(t *testing.T) {
			dir := t.TempDir()
			database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
			code := "ledger_unavailable"
			field := "databasePath"
			switch scenario {
			case "invalid database":
				writeStartupTestFile(t, database, "not a database")
			case "invalid preferences":
				writeStartupTestFile(t, preferences, "{}")
				code, field = "preferences_unavailable", "settingsPath"
			case "orphan WAL":
				writeStartupTestFile(t, database+"-wal", "preserve")
			case "no household with stored rows":
				db := newEmptyStartupDB(t, database)
				if err := sqlite.NewConfigurationRepository(db).SaveConfiguration("synthetic.marker", []byte("preserve")); err != nil {
					t.Fatal(err)
				}
				if err := db.Close(); err != nil {
					t.Fatal(err)
				}
			case "database equals preferences":
				preferences = database
				code, field = "preferences_unavailable", "settingsPath"
			case "case-folded path collision":
				preferences = filepath.Join(dir, "LEDGER.sqlite")
				code, field = "preferences_unavailable", "settingsPath"
			case "restore staging equals preferences":
				preferences = filepath.Join(dir, backup.StagingName(database))
				code, field = "preferences_unavailable", "settingsPath"
			}
			s, _, err := openStartup(database, preferences, "UTC")
			if s != nil {
				_ = s.close()
				t.Fatal("ambiguous files opened a startup session")
			}
			assertStartupError(t, err, code, field)
		})
	}
}

func TestNativeStartupRechecksLedgerAtCreate(t *testing.T) {
	dir := t.TempDir()
	database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
	s, _, err := openStartup(database, preferences, "UTC")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.close() })
	if unlock, err := backup.AcquireInstanceLock(database); !errors.Is(err, backup.ErrAlreadyRunning) {
		if unlock != nil {
			_ = unlock()
		}
		t.Fatalf("empty startup released the instance lock: %v", err)
	}
	writeStartupTestFile(t, database, "an unexpected file")
	input := household.CompleteOnboardingRequest{HouseholdName: "Synthetic", BaseCurrency: "USD", MemberNames: []string{"Owner"}}
	assertStartupError(t, s.management.completeOnboarding(t.Context(), input), "conflict", "")
	value, err := os.ReadFile(database)
	if err != nil || string(value) != "an unexpected file" {
		t.Fatalf("created over unexpected database: %v", err)
	}
}

func TestNativeStartupCreateRejectsRowsAddedAfterProbe(t *testing.T) {
	dir := t.TempDir()
	database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
	if err := newEmptyStartupDB(t, database).Close(); err != nil {
		t.Fatal(err)
	}
	s, _, err := openStartup(database, preferences, "UTC")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.close() })
	db, err := sqlite.OpenExisting(database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	repository := sqlite.NewConfigurationRepository(db)
	if err := repository.SaveConfiguration("synthetic.marker", []byte("preserve")); err != nil {
		t.Fatal(err)
	}
	input := household.CompleteOnboardingRequest{HouseholdName: "Synthetic", BaseCurrency: "USD", MemberNames: []string{"Owner"}}
	assertStartupError(t, s.management.completeOnboarding(t.Context(), input), "conflict", "")
	value, found, err := repository.LoadConfiguration("synthetic.marker")
	if err != nil || !found || string(value) != "preserve" {
		t.Fatalf("creation changed existing configuration: %v", err)
	}
	if created, err := sqlite.NewRepository(db).Household(t.Context()); err != nil || created != nil {
		t.Fatalf("creation persisted a household after conflict: %v", err)
	}
}

func TestNativeStartupLegacyManagementOpensEmptyFixture(t *testing.T) {
	dir := t.TempDir()
	database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
	if err := newEmptyStartupDB(t, database).Close(); err != nil {
		t.Fatal(err)
	}
	if err := settings.NewStore(preferences).Save(settings.Default()); err != nil {
		t.Fatal(err)
	}
	s, err := openManagement(database, preferences)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.close() })
	boot, err := s.management.app.Bootstrap(t.Context())
	if err != nil || boot.Household != nil {
		t.Fatalf("legacy ABI lost empty fixture support: %v", err)
	}
}

func TestNativeStartupValidationAndDirectoryRollback(t *testing.T) {
	dir := t.TempDir()
	database, preferences := filepath.Join(dir, "ledger.sqlite"), filepath.Join(dir, "preferences.json")
	db := newEmptyStartupDB(t, database)
	_, err := db.SQL.Exec(`CREATE TRIGGER synthetic_fail_group BEFORE INSERT ON account_groups BEGIN SELECT RAISE(ABORT, 'synthetic error'); END`)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	s, _, err := openStartup(database, preferences, "Pacific/Apia")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.close() })
	input := household.CompleteOnboardingRequest{HouseholdName: "Synthetic", BaseCurrency: "USD", MemberNames: []string{"Owner"}}
	for _, tc := range []struct {
		field string
		edit  func(*household.CompleteOnboardingRequest)
	}{
		{"householdName", func(v *household.CompleteOnboardingRequest) { v.HouseholdName = " " }},
		{"baseCurrency", func(v *household.CompleteOnboardingRequest) { v.BaseCurrency = "XXX" }},
		{"members", func(v *household.CompleteOnboardingRequest) { v.MemberNames = nil }},
		{"historyStartDate", func(v *household.CompleteOnboardingRequest) { v.HistoryStartDate = "9999-12-31" }},
		{"historyStartDate", func(v *household.CompleteOnboardingRequest) { v.HistoryStartDate = "2011-12-30" }},
	} {
		invalid := input
		tc.edit(&invalid)
		assertStartupError(t, s.management.completeOnboarding(t.Context(), invalid), "validation", tc.field)
	}
	if err := s.management.completeOnboarding(t.Context(), input); err == nil {
		t.Fatal("blocked group insert did not fail onboarding")
	}
	if s.management.restartRequired {
		t.Fatal("failed create consumed the empty session")
	}
	if err := s.management.requireEmptyLedger(t.Context()); err != nil {
		t.Fatalf("failed insert did not roll back the initialized data: %v", err)
	}
}

func newEmptyStartupDB(t *testing.T, path string) *sqlite.DB {
	t.Helper()
	db, err := sqlite.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	return db
}

func writeStartupTestFile(t *testing.T, path, value string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(value), 0o600); err != nil {
		t.Fatal(err)
	}
}

func assertStartupAbsent(t *testing.T, path string) {
	t.Helper()
	if _, err := os.Lstat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("expected %s to remain absent: %v", filepath.Base(path), err)
	}
}

func assertStartupError(t *testing.T, err error, code, field string) {
	t.Helper()
	var failure *apierror.WireError
	if !errors.As(err, &failure) || failure.Code != code || failure.Field != field {
		t.Fatalf("expected %s/%s, got %v", code, field, err)
	}
}
