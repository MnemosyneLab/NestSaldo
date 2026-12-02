package qaoverview

import (
	"path/filepath"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
)

func TestReadOnlyTrendDoesNotPresentDirtySnapshot(t *testing.T) {
	const dirty = "2026-11-29"
	now := time.Date(2026, 12, 1, 6, 0, 0, 0, time.UTC)
	evidence, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), "complete", now)
	if err != nil {
		t.Fatal(err)
	}
	date, prices, fx := evidence.Overview.ValuationReadDate, evidence.Overview.PriceReferenceDates, evidence.Overview.FXReferenceDates
	if date != "2026-12-01" || prices.Oldest != "2026-11-30" || fx.Oldest != dirty {
		t.Fatalf("reference dates: read %s, prices %+v, FX %+v", date, prices, fx)
	}
	db, err := sqlite.Open(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.SQL.Exec("UPDATE history_snapshot_state SET dirty_from=?, dirty_to=?, input_generation=input_generation+1", dirty, dirty); err != nil {
		_ = db.Close()
		t.Fatal(err)
	}
	if err := db.CheckpointWAL(t.Context()); err != nil {
		_ = db.Close()
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}

	readOnly, err := sqlite.OpenReadOnlyForVerify(evidence.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer readOnly.Close()
	app := application.NewService(sqlite.NewRepository(readOnly))
	app.SetClock(func() time.Time { return now })
	trend, err := portfolio.NewService(app).NetWorthTrend(application.WithReadOnlyTrend(t.Context()), "30d")
	if err != nil {
		t.Fatal(err)
	}
	var gaps []string
	for _, point := range trend.Points {
		if point.Status == "missing" && point.NetWorth == nil {
			gaps = append(gaps, point.LocalDate)
		}
	}
	if len(gaps) != 1 || gaps[0] != dirty {
		t.Fatalf("unexpected gaps: %v", gaps)
	}
}

func TestMaintenanceScenariosKeepManualAndExecutableWorkDistinct(t *testing.T) {
	now := time.Date(2026, 12, 1, 6, 0, 0, 0, time.UTC)
	for _, tt := range []struct {
		scenario, kind, action string
		executable             bool
	}{
		{"maintenance-manual", "missing_manual_price", "manual_entry", false},
		{"maintenance-manual", "missing_manual_fx", "manual_entry", false},
		{"maintenance-blocked", "missing_agent_price", "none", false},
		{"maintenance-snapshot", "snapshot_outdated", "repair", true},
	} {
		t.Run(tt.scenario+"/"+tt.kind, func(t *testing.T) {
			evidence, err := Seed(t.Context(), filepath.Join(t.TempDir(), "ledger"), tt.scenario, now)
			if err != nil {
				t.Fatal(err)
			}
			health := evidence.Health
			if health == nil || health.Healthy || (health.ExecutableCount > 0) != tt.executable {
				t.Fatalf("unexpected initial maintenance status: %+v", health)
			}
			for _, issue := range health.Issues {
				if issue.Kind == tt.kind && issue.Action == tt.action && issue.Executable == tt.executable {
					if tt.executable && (health.SnapshotDays != 1 || issue.RangeStart != "2026-11-30" || issue.RangeEnd != issue.RangeStart) {
						t.Fatalf("expected exactly one local date: %+v", health)
					}
					return
				}
			}
			t.Fatalf("expected local %s issue: %+v", tt.kind, health)
		})
	}
}
