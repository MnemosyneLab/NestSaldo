//go:build wailsledgerimport

package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"
	_ "time/tzdata"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/backup"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
)

const (
	sourceCommit = "b0734cd3f5d60a790c66c330aa23a1f6fa8f3cb6"
	nativeBase   = "8b4c7548a1d295f70ebc8a049b77ae6728427ac3d3f30e4d9d2e5e1f1f2912cf"
	sourceSchema = 23
	nativeSchema = 2
	ArchiveName  = "ledger" + backup.FileExt
	ReportName   = "migration-report.json"
)

type Report struct {
	WailsCommit     string         `json:"wailsCommit"`
	WailsSchema     int            `json:"wailsSchema"`
	NativeBase      string         `json:"nativeBase"`
	NativeSchema    int            `json:"nativeSchema"`
	BaseCurrency    string         `json:"baseCurrency"`
	Timezone        string         `json:"timezone"`
	FirstDay        string         `json:"firstDay"`
	LastClosedDay   string         `json:"lastClosedDay,omitempty"`
	CheckOnly       bool           `json:"checkOnly"`
	CopiedRows      map[string]int `json:"copiedRows"`
	TransformedRows map[string]int `json:"transformedRows"`
	ExcludedRows    map[string]int `json:"excludedRows"`
	SnapshotDays    int            `json:"rebuiltSnapshotDays"`
	IncompleteDays  int            `json:"incompleteSnapshotDays"`
	ReviewPairs     int            `json:"rebuiltReviewRuleInstrumentPairs"`
	ReviewDays      int            `json:"rebuiltReviewDailyResults"`
	Archive         string         `json:"archive,omitempty"`
}

func run(ctx context.Context, source, output string, checkOnly bool, clock func() time.Time) (Report, error) {
	report := Report{
		WailsCommit: sourceCommit, WailsSchema: sourceSchema, NativeBase: nativeBase, NativeSchema: nativeSchema,
		CheckOnly: checkOnly, CopiedRows: map[string]int{}, TransformedRows: map[string]int{}, ExcludedRows: map[string]int{},
	}
	if sqlite.CurrentSchemaVersion != nativeSchema {
		return Report{}, errors.New("the native schema changed; re-audit the Wails importer")
	}
	source, err := sourcePath(source)
	if err != nil {
		return Report{}, err
	}
	parent := ""
	if checkOnly {
		if output != "" {
			return Report{}, errors.New("--check and --output are mutually exclusive")
		}
	} else {
		output, err = newOutputPath(output)
		if err != nil {
			return Report{}, err
		}
		parent = filepath.Dir(output)
	}

	work, err := os.MkdirTemp(parent, ".nestworth-wails-import-")
	if err != nil {
		return Report{}, fmt.Errorf("create private staging directory: %w", err)
	}
	defer os.RemoveAll(work)
	source, err = stageSource(ctx, work, source)
	if err != nil {
		return Report{}, fmt.Errorf("stage a read-only copy of the Wails database: %w", err)
	}
	staged := filepath.Join(work, "output")
	if err := os.Mkdir(staged, 0o700); err != nil {
		return Report{}, err
	}
	dbPath := filepath.Join(work, "native.sqlite")
	db, err := sqlite.Open(dbPath)
	if err != nil {
		return Report{}, fmt.Errorf("initialize native database: %w", err)
	}
	defer db.Close()

	prefs, err := copyLedger(ctx, db, source, &report)
	if err != nil {
		return Report{}, fmt.Errorf("convert Wails ledger: %w", err)
	}
	now := clock()
	app := application.NewService(sqlite.NewRepository(db))
	app.SetClock(func() time.Time { return now })
	if err := app.SetStoredFXProvider(prefs.FXProvider); err != nil {
		return Report{}, err
	}
	app.SetQuoteCacheTTL(prefs.QuoteCacheTTLDuration())
	if err := db.Verify(ctx); err != nil {
		return Report{}, fmt.Errorf("verify imported native facts: %w", err)
	}
	var legacy int
	if err := db.SQL.QueryRowContext(ctx, `SELECT count(*) FROM sqlite_schema WHERE
		instr(lower(COALESCE(sql, '')), 'liquidity_policies') > 0 OR
		instr(lower(COALESCE(sql, '')), 'liquidity_reservations') > 0 OR
		instr(lower(COALESCE(sql, '')), 'product_operation_reservations') > 0`).Scan(&legacy); err != nil {
		return Report{}, err
	}
	if legacy != 0 {
		return Report{}, errors.New("the destination contains retired schema objects")
	}
	if _, err := app.Overview(ctx, domain.AccountFilter{}); err != nil {
		return Report{}, fmt.Errorf("read current native valuation: %w", err)
	}
	if err := rebuildSnapshots(ctx, app, db, now, &report); err != nil {
		return Report{}, fmt.Errorf("rebuild native valuation history: %w", err)
	}
	if err := rebuildReview(ctx, app, db, &report); err != nil {
		return Report{}, fmt.Errorf("rebuild native investment review: %w", err)
	}

	// Use the same writer and database validation as a normal native backup.
	app.SetBackup(backup.NewRuntime())
	app.SetLiveDatabasePath(dbPath)
	settingsJSON, err := settings.PresentationJSON(prefs)
	if err != nil {
		return Report{}, err
	}
	archive := filepath.Join(staged, ArchiveName)
	if _, err := app.CreateBackup(ctx, archive, settingsJSON); err != nil {
		return Report{}, fmt.Errorf("stage verified native backup: %w", err)
	}
	if err := db.Close(); err != nil {
		return Report{}, fmt.Errorf("close native database: %w", err)
	}
	if err := ctx.Err(); err != nil {
		return Report{}, err
	}
	if checkOnly {
		return report, nil
	}

	report.Archive = ArchiveName
	raw, err := jsoncodec.MarshalIndent(report, "", "  ")
	if err != nil {
		return Report{}, err
	}
	if err := os.WriteFile(filepath.Join(staged, ReportName), append(raw, '\n'), 0o600); err != nil {
		return Report{}, err
	}
	if err := publishDirectory(staged, output); err != nil {
		return Report{}, fmt.Errorf("publish output directory: %w", err)
	}
	return report, nil
}

func sourcePath(path string) (string, error) {
	if path == "" {
		return "", errors.New("--source must name a trusted Wails SQLite database")
	}
	absolute, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	path, err = filepath.EvalSymlinks(absolute)
	if err != nil {
		return "", fmt.Errorf("resolve source: %w", err)
	}
	info, err := os.Stat(path)
	if err != nil {
		return "", fmt.Errorf("inspect source: %w", err)
	}
	if !info.Mode().IsRegular() {
		return "", errors.New("the source must be a regular SQLite file")
	}
	return path, nil
}

func newOutputPath(path string) (string, error) {
	if path == "" {
		return "", errors.New("--output must name a new directory")
	}
	absolute, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	parent, err := filepath.EvalSymlinks(filepath.Dir(absolute))
	if err != nil {
		return "", fmt.Errorf("resolve output parent (must already exist): %w", err)
	}
	path = filepath.Join(parent, filepath.Base(absolute))
	if _, err := os.Lstat(path); err == nil {
		return "", fmt.Errorf("output already exists: %w", os.ErrExist)
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", fmt.Errorf("inspect output: %w", err)
	}
	return path, nil
}

func rebuildSnapshots(ctx context.Context, app *application.Service, db *sqlite.DB, now time.Time, report *Report) error {
	origin, err := app.HistoryOrigin(ctx)
	if err != nil {
		return err
	}
	if origin == nil {
		return errors.New("missing history origin")
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return err
	}
	report.FirstDay = origin.StartedAt.In(location).Format(time.DateOnly)
	first, err := time.Parse(time.DateOnly, report.FirstDay)
	if err != nil {
		return err
	}
	today, err := time.Parse(time.DateOnly, now.In(location).Format(time.DateOnly))
	if err != nil {
		return err
	}
	if first.After(today) {
		return errors.New("history origin is after the current ledger date")
	}
	last := today.AddDate(0, 0, -1)
	for day := first; !day.After(last); {
		// The native snapshot service accepts up to 31 civil dates per request.
		end := day.AddDate(0, 0, 30)
		if end.After(last) {
			end = last
		}
		if _, err := app.RebuildHistoricalSnapshots(ctx, day.Format(time.DateOnly), end.Format(time.DateOnly)); err != nil {
			return err
		}
		day = end.AddDate(0, 0, 1)
	}
	var lastDay string
	if err := db.SQL.QueryRowContext(ctx, `SELECT COUNT(*), COUNT(CASE WHEN complete=0 THEN 1 END),
		COALESCE(MAX(local_date),'') FROM daily_valuation_snapshots`).Scan(&report.SnapshotDays, &report.IncompleteDays, &lastDay); err != nil {
		return err
	}
	report.LastClosedDay = lastDay
	return nil
}
