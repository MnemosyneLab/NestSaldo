//go:build perf

package application

import (
	"bytes"
	"crypto/sha256"
	"fmt"
	"os"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture/repos"
)

func TestAnalysisReadBenchmark(t *testing.T) {
	const historyDays = 400
	start := time.Date(2025, 10, 17, 12, 0, 0, 0, time.UTC)
	now := start.AddDate(0, 0, historyDays)
	end := now.AddDate(0, 0, -1)
	var source reviewFullPipelineFixture
	// Use a new path for the first revision. A second revision can read the
	// same synthetic ledger and compare output hashes, including identities.
	path := os.Getenv("NESTSALDO_ANALYSIS_BENCH_DB")
	if path != "" {
		if _, err := os.Stat(path); err == nil {
			db, err := sqlite.Open(path)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { db.Close() })
			app := NewService(repos.New(db))
			app.setClock(func() time.Time { return now })
			source = reviewFullPipelineFixture{service: app, db: db, dbPath: path, start: start, now: &now}
		} else if !os.IsNotExist(err) {
			t.Fatal(err)
		}
	}
	if source.db == nil {
		source = newReviewPerfFixture(t, reviewPerfConfig{Accounts: 2, Instruments: 10, Holdings: 10, Rules: 1,
			HistoryDays: historyDays, Quotes: 8000, CashActivities: 126, MixedActivities: 12})
		for _, sql := range []string{
			`UPDATE instrument_quotes SET source_policy_version='synthetic-agent-close' WHERE source_kind='agent'`,
			`UPDATE fx_quotes SET observation_kind='manual'`,
		} {
			if _, err := source.db.SQL.ExecContext(t.Context(), sql); err != nil {
				t.Fatal(err)
			}
		}
		if err := source.service.ensureClosedDaySnapshots(t.Context(), start.Format(time.DateOnly), end.Format(time.DateOnly)); err != nil {
			t.Fatal(err)
		}
		if path != "" {
			if _, err := source.db.SQL.ExecContext(t.Context(), "VACUUM INTO ?", path); err != nil {
				t.Fatal(err)
			}
		}
	}
	for _, days := range []int{30, 90, 365} {
		query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, Basis: domain.ReturnBasisInvestment,
			From: domain.LocalDate(end.AddDate(0, 0, 1-days).Format(time.DateOnly)), To: domain.LocalDate(end.Format(time.DateOnly)),
			Valuation: domain.ValuationBase, IncludeCash: true}
		for _, name := range []string{"asset", "return"} {
			t.Run(fmt.Sprintf("%s/%dd", name, days), func(t *testing.T) {
				run := cloneReviewPerfFixture(t, source)
				metrics := enableReviewSQLMetrics(t, run)
				var cold []byte
				for _, mode := range []string{"cold", "hot"} {
					metrics.reset()
					started := time.Now()
					var result any
					var err error
					if name == "asset" {
						result, err = run.service.NativeAssetChange(t.Context(), query)
					} else {
						result, err = run.service.ReturnCalendar(t.Context(), query, "", "day")
					}
					elapsed := time.Since(started)
					if err != nil {
						t.Fatal(err)
					}
					encoded, err := jsoncodec.Marshal(result)
					if err != nil {
						t.Fatal(err)
					}
					if mode == "cold" {
						cold = encoded
					} else if !bytes.Equal(cold, encoded) {
						t.Fatal("cold and hot outputs differ")
					}
					stats := metrics.snapshot(0)
					t.Logf("%s %s..%s elapsed=%s sha256=%x %s by read source=%v", mode, query.From, query.To, elapsed,
						sha256.Sum256(encoded), stats.summary(), analysisReadCounts(stats))
				}
			})
		}
	}
}
