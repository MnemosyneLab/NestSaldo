package application

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestLatestOnlyReviewDoesNotFetchHistoryOrRebuildSnapshots(t *testing.T) {
	equity := &syncFakeProvider{key: YahooFinanceProviderKey}
	service, repo, first, _ := newSyncFixture(t, equity, &syncFakeProvider{key: CoinGeckoProviderKey})
	ctx := t.Context()
	request := SyncRequest{Scope: SyncScopeInstrument, InstrumentID: first.ID.String(), LatestOnly: true}
	plan, err := service.ReviewMarketDataSync(ctx, request)
	if err != nil || plan.ReviewID == "" || plan.EstimatedRequestCount != 1 || plan.InstrumentTargets != 0 ||
		plan.FetchRanges != 0 || plan.SnapshotWorkEstimate != 0 || len(plan.Items) != 1 || plan.Items[0].Kind != "latest_instrument" {
		t.Fatalf("latest review includes unexpected work: %+v %v", plan, err)
	}
	if facts, err := service.InstrumentQuoteHistory(ctx, first.ID); err != nil || len(facts) != 0 {
		t.Fatalf("review wrote quote facts: %+v %v", facts, err)
	}
	wrong := request
	wrong.LatestOnly = false
	_, err = service.ConfirmMarketDataSync(ctx, wrong, plan.ReviewID)
	var problem *domain.Error
	if !errors.As(err, &problem) || problem.Code != domain.ErrStalePreview {
		t.Fatalf("full repair reused latest-only approval: %v", err)
	}
	start, err := service.ConfirmMarketDataSync(ctx, request, plan.ReviewID)
	if err != nil || start.Job.JobID == "" || start.Job.TargetCount != 1 {
		t.Fatalf("start latest sync: %+v %v", start, err)
	}
	job := waitSyncTerminal(t, service)
	service.syncWG.Wait()
	if job.Outcome != SyncOutcomeSucceeded || job.CompletedTargets != 1 || job.CompletedRequests != 1 ||
		job.SnapshotDaysPlanned != 0 || job.SnapshotDaysRebuilt != 0 || equity.historyCalls != 0 {
		t.Fatalf("latest-only worker changed scope: %+v, history=%d", job, equity.historyCalls)
	}
	stored, err := service.CurrentInstrumentQuote(ctx, first.ID)
	if err != nil || stored == nil || stored.UnitPrice.Canonical() != "185.25" {
		t.Fatalf("latest quote did not persist: %+v %v", stored, err)
	}
	snapshots, err := repo.ListDailyValuationSnapshots(ctx, first.HouseholdID, time.Time{}, time.Time{})
	if err != nil || len(snapshots) != 0 {
		t.Fatalf("unexpected snapshots after latest refresh: %+v %v", snapshots, err)
	}
	cached, err := service.ReviewMarketDataSync(ctx, request)
	if err != nil || cached.EstimatedRequestCount != 0 || len(cached.Items) != 1 || cached.Items[0].Status != "cached" {
		t.Fatalf("latest-only review ignored freshness: %+v %v", cached, err)
	}
	request.ForceRecheck = true
	forced, err := service.ReviewMarketDataSync(ctx, request)
	if err != nil || forced.EstimatedRequestCount != 1 || forced.SnapshotWorkEstimate != 0 {
		t.Fatalf("force-latest did not preserve its distinct review: %+v %v", forced, err)
	}
}

type dryLatestProvider struct {
	*syncFakeProvider
	keyMissing bool
	entered    chan struct{}
}

func (p *dryLatestProvider) LocalConfigStatus(context.Context) (string, string) {
	if p.keyMissing {
		return ProviderConfigMissingKey, "missing_provider_key"
	}
	return ProviderConfigOK, ""
}

func (p *dryLatestProvider) LatestInstrument(ctx context.Context, _ InstrumentMarketIdentity) (LatestInstrumentQuote, error) {
	close(p.entered)
	<-ctx.Done()
	return LatestInstrumentQuote{}, ctx.Err()
}

func TestLatestOnlyReviewReportsLocalPrerequisitesAndHonorsCancel(t *testing.T) {
	provider := &dryLatestProvider{syncFakeProvider: &syncFakeProvider{key: YahooFinanceProviderKey}, keyMissing: true, entered: make(chan struct{})}
	service, _, first, _ := newSyncFixture(t, provider, &syncFakeProvider{key: CoinGeckoProviderKey})
	ctx := t.Context()
	request := SyncRequest{Scope: SyncScopeInstrument, InstrumentID: first.ID.String(), LatestOnly: true}
	blocked, err := service.ReviewMarketDataSync(ctx, request)
	if err != nil || len(blocked.Unresolved) != 1 || blocked.Unresolved[0].Code != ProviderConfigMissingKey || blocked.EstimatedRequestCount != 0 {
		t.Fatalf("latest review hid its missing provider prerequisite: %+v %v", blocked, err)
	}
	provider.keyMissing = false
	plan, err := service.ReviewMarketDataSync(ctx, request)
	if err != nil || plan.EstimatedRequestCount != 1 {
		t.Fatalf("configured review did not provide one target: %+v %v", plan, err)
	}
	start, err := service.ConfirmMarketDataSync(ctx, request, plan.ReviewID)
	if err != nil || start.Job.JobID == "" {
		t.Fatalf("could not start controlled worker: %+v %v", start, err)
	}
	select {
	case <-provider.entered:
	case <-time.After(3 * time.Second):
		t.Fatal("controlled latest worker did not start")
	}
	if _, ok := service.CancelSyncJob(start.Job.JobID); !ok {
		t.Fatal("could not cancel the admitted job")
	}
	done := waitSyncTerminal(t, service)
	service.syncWG.Wait()
	facts, err := service.InstrumentQuoteHistory(ctx, first.ID)
	if err != nil || len(facts) != 0 || done.Outcome != SyncOutcomeCancelled || done.SnapshotDaysRebuilt != 0 || provider.historyCalls != 0 {
		t.Fatalf("cancelled job wrote quote/history/snapshot facts: %+v %+v %v", done, facts, err)
	}
}

type auditedLatestProvider struct {
	*syncFakeProvider
	latestFXCalls int
}

func (p *auditedLatestProvider) LatestFX(ctx context.Context, identity FXMarketIdentity) (LatestFXQuote, error) {
	p.latestFXCalls++
	return p.syncFakeProvider.LatestFX(ctx, identity)
}

func TestLatestOnlyMetalDoesNotAddUnreviewedFXRequests(t *testing.T) {
	provider := &auditedLatestProvider{syncFakeProvider: &syncFakeProvider{key: YahooFinanceProviderKey}}
	service, _, _, _ := newSyncFixture(t, provider, &syncFakeProvider{key: CoinGeckoProviderKey})
	provider.now = service.clock()
	ctx := t.Context()
	metal, err := service.CreateInstrument(ctx, InstrumentInput{
		Name: "Synthetic gold", Type: "precious_metal", QuoteCurrency: "SGD", QuoteSource: "provider",
		ProviderKey: YahooFinanceProviderKey, ProviderSymbol: "GC=F", MarketCode: domain.MetalFuturesMarket, MetalTemplate: "gold", QuantityUnit: "g",
	})
	if err != nil {
		t.Fatal(err)
	}
	addSyncHoldings(t, service, metal)
	request := SyncRequest{Scope: SyncScopeInstrument, InstrumentID: metal.ID.String(), LatestOnly: true}
	blocked, err := service.ReviewMarketDataSync(ctx, request)
	if err != nil || blocked.EstimatedRequestCount != 0 || len(blocked.Unresolved) != 1 || blocked.Unresolved[0].Code != "metal_fx_dependency" {
		t.Fatalf("unreviewed FX dependency was not declared: %+v %v", blocked, err)
	}
	if _, err := service.SetFXPreference(ctx, "USD", "SGD", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := service.AppendManualFXQuote(ctx, "USD", "SGD", "1.25", "2026-09-09"); err != nil {
		t.Fatal(err)
	}
	plan, err := service.ReviewMarketDataSync(ctx, request)
	if err != nil || plan.EstimatedRequestCount != 1 || len(plan.Unresolved) != 0 {
		t.Fatalf("local FX did not unblock the reviewed target: %+v %v", plan, err)
	}
	if _, err := service.ConfirmMarketDataSync(ctx, request, plan.ReviewID); err != nil {
		t.Fatal(err)
	}
	job := waitSyncTerminal(t, service)
	service.syncWG.Wait()
	stored, err := service.CurrentInstrumentQuote(ctx, metal.ID)
	if err != nil || stored == nil || stored.Currency != "SGD" || job.Outcome != SyncOutcomeSucceeded || provider.latestFXCalls != 0 {
		t.Fatalf("latest-only used an unapproved provider leg: quote=%+v job=%+v providerFX=%d err=%v", stored, job, provider.latestFXCalls, err)
	}
}
