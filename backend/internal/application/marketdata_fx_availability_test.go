package application

import (
	"context"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture/repos"
)

func TestFXOpeningReferenceAwaitsPublicationWhenAllEarlierDatesChecked(t *testing.T) {
	now := time.Date(2026, 12, 1, 17, 0, 0, 0, time.UTC) // December 2 in Singapore.
	coverage := domain.FXHistoryCoverage{NoObservationCheckedAt: map[string]time.Time{}}
	for day := 1; day <= 30; day++ {
		date := time.Date(2026, 11, day, 0, 0, 0, 0, time.UTC).Format(time.DateOnly)
		coverage.NoObservationDates = append(coverage.NoObservationDates, date)
		coverage.NoObservationCheckedAt[date] = now
	}
	plan := HistoryRepairPlan{OriginLocalDate: "2026-12-02", YesterdayLocal: "2026-12-01"}
	status, err := evaluateFXAvailability(plan, FrankfurterProviderKey, coverage, nil, now, false)
	nextUTC := time.Date(2026, 12, 2, 0, 0, 0, 0, time.UTC)
	if err != nil || status.PendingDate != "2026-12-01" || !status.OpeningMissing || status.NeedsManual || len(status.fetch) != 0 || !status.NextCheckAt.Equal(nextUTC) {
		t.Fatalf("unpublished opening candidate should have a check time and no repair work: %+v, %v", status, err)
	}
	status, err = evaluateFXAvailability(plan, FrankfurterProviderKey, coverage, nil, now.Add(8*time.Hour), false)
	if err != nil || len(status.OpeningWork) == 0 || status.OpeningWork[0].Start != "2026-12-01" {
		t.Fatalf("after publication boundary, the opening reference should be runnable: %+v, %v", status, err)
	}
}

func TestSingleFXRepairForNewSingaporeLedger(t *testing.T) {
	for _, scenario := range []struct {
		name, origin, missing string
		networkFailure        bool
	}{
		{name: "published opening reference", origin: "2026-12-02"},
		{name: "published historical gap", origin: "2026-11-30", missing: "2026-12-01"},
		{name: "network failure does not qualify a latest quote", origin: "2026-12-02", networkFailure: true},
	} {
		t.Run(scenario.name, func(t *testing.T) {
			ctx := t.Context()
			now := time.Date(2026, 12, 2, 4, 30, 0, 0, time.UTC)
			var requests []DateRange
			provider := &syncFakeProvider{key: FrankfurterProviderKey, now: now,
				fx: func(_ context.Context, pair FXMarketIdentity, span DateRange) (MappingOutcome[FXDailyObservation], error) {
					if pair.BaseCurrency != "CNY" || pair.QuoteCurrency != "USD" || span.End > "2026-12-01" {
						t.Errorf("out-of-scope or unpublished request: %+v %+v", pair, span)
					}
					requests = append(requests, span)
					if scenario.networkFailure {
						return MappingOutcome[FXDailyObservation]{}, &domain.Error{Code: domain.ErrProviderUnavailable}
					}
					anchor := "2026-12-01"
					if scenario.missing != "" {
						anchor = "2026-11-27"
					}
					effective, err := domain.FrankfurterReferenceEligibleAt(anchor)
					if err != nil {
						t.Error(err)
					}
					verified := []DateRange{span}
					if scenario.missing != "" {
						// This response establishes the anchor without verifying the
						// final requested day. The gap must stay runnable.
						verified[0].End = "2026-11-30"
					}
					return MappingOutcome[FXDailyObservation]{Status: MappingMapped, Batch: HistoryBatch[FXDailyObservation]{
						Observations: []FXDailyObservation{{MarketDate: MarketDate(anchor), Rate: "0.15", BaseCurrency: "CNY", QuoteCurrency: "USD",
							Kind: FXObservationDailyReference, ValueEffectiveAt: effective, TimestampBasis: TimestampBasisPolicyDerived}},
						VerifiedRanges: verified,
						Evidence:       ResponseEvidence{Adapter: "frankfurter", SourcePolicy: domain.FrankfurterV2BlendedPolicy},
					}}, nil
				},
			}
			service, repo := singleFXFixture(t, provider, now, scenario.origin)
			request := SyncRequest{Scope: SyncScopeFX, CurrencyA: "CNY", CurrencyB: "USD", RefreshLatest: true}
			plan, err := service.ReviewMarketDataSync(ctx, request)
			if err != nil || plan.FXTargets == 0 || plan.LatestFXCount != 1 || len(requests) != 0 {
				t.Fatalf("local preview = %+v, %v, calls = %v", plan, err, requests)
			}
			started, err := service.ConfirmMarketDataSync(ctx, request, plan.ReviewID)
			if err != nil || started.Conflict || started.Job.JobID == "" {
				t.Fatalf("start = %+v, %v", started, err)
			}
			job := waitSyncTerminal(t, service)
			service.syncWG.Wait()
			current, err := service.FXAvailability(ctx, "CNY", "USD")
			if err != nil || current == nil || !current.CurrentAvailable || len(requests) == 0 {
				t.Fatalf("availability = %+v, %v, requests %v, job %+v", current, err, requests, job)
			}
			hh, err := service.requireHousehold(ctx)
			if err != nil {
				t.Fatal(err)
			}
			quotes, err := repo.ListFXQuotes(ctx, hh.ID)
			if err != nil {
				t.Fatal(err)
			}
			for _, quote := range quotes {
				if quote.QuoteCurrency != "USD" || quote.ObservationKind == "latest" && quote.EffectiveDate != "" {
					t.Fatalf("invalid scoped quote %+v", quote)
				}
			}
			if scenario.networkFailure {
				if !current.OpeningMissing || len(current.OpeningWork) == 0 || len(quotes) != 1 || job.Outcome != SyncOutcomePartial || len(job.Blockers) == 0 {
					t.Fatalf("failure lost its opening gap or error: %+v, quotes %+v, job %+v", current, quotes, job)
				}
			} else if scenario.missing != "" {
				if current.OpeningMissing || len(current.Missing) != 1 || string(current.Missing[0].Start) != scenario.missing {
					t.Fatalf("published gap = %+v", current)
				}
				retry, err := service.ReviewMarketDataSync(ctx, request)
				if err != nil || retry.FXTargets == 0 {
					t.Fatalf("gap has no retry: %+v, %v", retry, err)
				}
			} else if job.Outcome != SyncOutcomeSucceeded || current.OpeningAnchor != "2026-12-01" || current.PendingDate != "2026-12-02" || len(current.Missing) != 0 || len(quotes) != 2 {
				t.Fatalf("published opening and pending today = %+v, quotes %+v, job %+v", current, quotes, job)
			}
			health, err := service.ScanMarketDataHealth(ctx)
			if err != nil {
				t.Fatal(err)
			}
			var pending, repair bool
			for _, issue := range health.Issues {
				if issue.TargetKey != "fx:CNY/USD" {
					continue
				}
				pending = pending || (issue.Kind == "fx_pending_publication" && !issue.Executable && issue.Severity == HealthSeverityInfo)
				repair = repair || (issue.Kind == HealthKindMissingFXHistory && issue.Executable)
			}
			if repair != (scenario.missing != "" || scenario.networkFailure) || (scenario.missing == "" && !pending) {
				t.Fatalf("health disagrees with the repair and publication state: %+v", health.Issues)
			}
			snapshots, err := repo.ListDailyValuationSnapshots(ctx, hh.ID, time.Time{}, time.Time{})
			if err != nil {
				t.Fatal(err)
			}
			for _, snapshot := range snapshots {
				if snapshot.LocalDate < scenario.origin || snapshot.LocalDate >= "2026-12-02" {
					t.Fatalf("out-of-ledger snapshot: %s", snapshot.LocalDate)
				}
			}
		})
	}
}

func singleFXFixture(t *testing.T, provider MarketDataProvider, now time.Time, origin string) (*Service, *sqlite.Repository) {
	t.Helper()
	db, err := sqlite.Open(t.TempDir() + "/fx.db")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	repo := repos.New(db)
	service := NewService(repo, NewMarketDataRegistryWithDefault(FrankfurterProviderKey, provider))
	service.SetLiveDatabasePath(db.Path)
	service.SetHistoryPersister(testHistoryPersist{repo: repo})
	service.setClock(func() time.Time { return now })
	service.syncSleep = func(ctx context.Context, _ time.Duration) error { return ctx.Err() }
	ctx := t.Context()
	if err := service.CompleteOnboarding(ctx, OnboardingInput{HouseholdName: "FX QA", MemberNames: []string{"Owner"}, BaseCurrency: "CNY", Timezone: "Asia/Singapore", HistoryStartDate: origin}); err != nil {
		t.Fatal(err)
	}
	bootstrap, err := service.Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	_, err = service.CreateAccount(ctx, AccountInput{Name: "USD Bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance",
		DefaultCurrency: "USD", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{bootstrap.Members[0].ID}, InitialAmount: "100"})
	if err != nil {
		t.Fatal(err)
	}
	for _, counter := range []string{"USD", "SGD"} {
		if _, err := service.SetFXPreference(ctx, "CNY", counter, "provider"); err != nil {
			t.Fatal(err)
		}
	}
	return service, repo
}
