package application

import (
	"context"
	"errors"
	"math/big"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestTransferAcquisitionFXCacheScopeAndCancellation(t *testing.T) {
	t.Parallel()
	f := newGainReadModelFixture(t, "CNY")
	h := f.addHolding(f.addAccount("Source"), "Synthetic ETF", "USD", "1", "10", "10")
	g := f.service()
	replay := newGainSnapshotReplay(f.inputs)
	cutoff := domain.CostBasisBoundary{EffectiveAt: f.now}
	lookup := func(ctx context.Context) (*big.Rat, bool, error) {
		return g.transferAcquisitionFX(ctx, f.inputs.Portfolio, "USD", h.ID, cutoff, replay, f.inputs.HistoricalFXQuotes, f.inputs.Portfolio.Origin)
	}
	lookups := 0
	countLookup := func() string {
		lookups++
		return ""
	}
	g.SetFXProviderKey(countLookup)
	for range 2 {
		if rate, ok, err := lookup(t.Context()); err != nil || ok || rate != nil {
			t.Fatalf("missing FX: %v, %t, %v", rate, ok, err)
		}
	}
	if lookups != 1 {
		t.Fatalf("missing FX was selected %d times, want once", lookups)
	}

	// The next read has new evidence. Cancel during selection so even a fully
	// computed ratio cannot be published by the interrupted call.
	f.addInverseFX("USD", "CNY", "7", f.inputs.Portfolio.Origin.StartedAt)
	replay = newGainSnapshotReplay(f.inputs)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	g.SetFXProviderKey(func() string {
		cancel()
		return countLookup()
	})
	if rate, ok, err := lookup(ctx); !errors.Is(err, context.Canceled) || ok || rate != nil {
		t.Fatalf("interrupted FX: %v, %t, %v", rate, ok, err)
	}
	g.SetFXProviderKey(countLookup)
	for range 3 {
		rate, ok, err := lookup(t.Context())
		if err != nil || !ok || rate.RatString() != "1/7" {
			t.Fatalf("expected an independent exact 1/7: %v, %t, %v", rate, ok, err)
		}
		rate.SetInt64(99)
	}
	if lookups != 3 {
		t.Fatalf("want one missing, one cancelled and one successful lookup, got %d", lookups)
	}
	if rate, ok, err := lookup(ctx); !errors.Is(err, context.Canceled) || ok || rate != nil {
		t.Fatalf("cancelled cache hit: %v, %t, %v", rate, ok, err)
	}
}

func TestTransferAcquisitionFXRetryAndOrderingBoundary(t *testing.T) {
	t.Parallel()
	f := newGainReadModelFixture(t, "CNY")
	unit := reconciliationUnitCost(t, "10")
	buy := domain.CostBasisEvent{Kind: domain.CostBasisBuy, Quantity: mustQuantity(t, "1"), UnitCost: &unit,
		EffectiveAt: f.now, CreatedAt: f.now, OrderingID: "00000000-0000-4000-8000-000000000002"}
	h := f.addHolding(f.addAccount("Source"), "Synthetic ETF", "USD", "1", "10", "10", buy)
	f.addFX("USD", "CNY", "6", f.inputs.Portfolio.Origin.StartedAt.Format(time.RFC3339))
	f.addFX("USD", "CNY", "8", f.now.Format(time.RFC3339))
	g := f.service()
	failure := errors.New("transient cost source read failure")
	repo := &reconciliationCostFault{eventsErr: failure, overrideEvents: true, events: f.inputs.CostEvents[h.ID], overrideStarting: true}
	replay := newCostBasisReplayContext(repo)
	lookup := func(cutoff domain.CostBasisBoundary) (*big.Rat, bool, error) {
		return g.transferAcquisitionFX(t.Context(), f.inputs.Portfolio, "USD", h.ID, cutoff, replay, f.inputs.HistoricalFXQuotes, f.inputs.Portfolio.Origin)
	}
	before, after := buy.Boundary(), buy.Boundary()
	before.OrderingID = "00000000-0000-4000-8000-000000000001"
	after.OrderingID = "00000000-0000-4000-8000-000000000003"
	if rate, ok, err := lookup(before); !errors.Is(err, failure) || ok || rate != nil {
		t.Fatalf("expected source error: %v, %t, %v", rate, ok, err)
	}
	repo.eventsErr = nil
	if rate, ok, err := lookup(before); err != nil || !ok || rate.RatString() != "6" {
		t.Fatalf("before buy: %v, %t, %v", rate, ok, err)
	}
	if rate, ok, err := lookup(after); err != nil || !ok || rate.RatString() != "7" {
		t.Fatalf("after buy: %v, %t, %v", rate, ok, err)
	}
}

func TestTransferAcquisitionFXWorkPerSnapshot(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name     string
		accounts int
	}{
		{"round trips", 2},
		{"three accounts", 3},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newAccountingGainFixtureCurrency(t, "3", "10", "USD")
			if _, err := f.service.AppendManualFXQuote(t.Context(), "USD", "CNY", "8", f.now.Format(time.RFC3339)); err != nil {
				t.Fatal(err)
			}
			// Every FX selection reads the provider key. Count only gain lookups,
			// excluding the independent portfolio projection and transfer writes.
			lookups := 0
			f.service.gain.SetFXProviderKey(func() string {
				lookups++
				return f.service.FXProviderKey()
			})
			for n := 1; n <= 32; n++ {
				destination := n % tc.accounts
				f.transfer(t, (n-1)%tc.accounts, destination, "3", f.now)
				f.now = f.now.Add(time.Minute)
				if n != 4 && n != 16 && n != 24 && n != 32 {
					continue
				}
				lookups = 0
				data, err := f.service.InvestmentAssets(t.Context(), nil, nil, false)
				if err != nil || len(data.Positions) != 1 {
					t.Fatalf("%d transfers: %d positions, %v", n, len(data.Positions), err)
				}
				// One current selection and at most one original acquisition per
				// distinct source boundary, plus the visible holding itself.
				if lookups == 0 || lookups > n+2 {
					t.Fatalf("%d transfers: %d gain FX selections, want at most %d", n, lookups, n+2)
				}
				row := data.Positions[0]
				amounts := row.Holdings.Amounts
				if amounts.Quantity != "3" || amounts.TotalCost == nil || amounts.TotalCost.Amount != "30" ||
					amounts.UnrealizedGain == nil || amounts.UnrealizedGain.Amount != "0" || row.BaseValue == nil || row.BaseValue.Amount != "240" {
					t.Fatalf("%d transfers: unexpected position %+v", n, row)
				}
				gain, err := f.service.HoldingGain(t.Context(), f.holdings[destination].ID)
				if err != nil || !gain.Available || gain.TotalCostBase == nil || gain.TotalCostBase.Amount != "180" ||
					gain.UnrealizedGainBase == nil || gain.UnrealizedGainBase.Amount != "60" || gain.CurrencyMovement == nil || gain.CurrencyMovement.Amount != "60" {
					t.Fatalf("%d transfers: gain %+v, %v", n, gain, err)
				}
			}
		})
	}
}

func TestTransferAcquisitionFXSameInstantCorrectionSaleAndUndo(t *testing.T) {
	t.Parallel()
	f := newAccountingGainFixtureCurrency(t, "3", "10", "USD")
	ctx := t.Context()
	effective := f.now
	if _, err := f.service.AppendManualFXQuote(ctx, "USD", "CNY", "8", effective.Format(time.RFC3339)); err != nil {
		t.Fatal(err)
	}
	// The first transfer carries only origin units acquired at 6. A buy at 8
	// changes the source's blended FX before its second same-instant transfer.
	f.transfer(t, 0, 1, "1", effective)
	f.now = f.now.Add(time.Minute)
	buy := domain.TradeInput{HouseholdID: f.boot.Household.ID, Side: domain.TradeBuy, SettlementAccountID: f.accounts[0].Account.ID,
		HoldingID: f.holdings[0].ID, InstrumentID: f.instrument.ID, Quantity: mustQuantity(t, "2"), Gross: mustMoney(t, "20", "USD"), EffectiveAt: effective}
	original, err := f.service.RecordChange(ctx, buy)
	if err != nil {
		t.Fatal(err)
	}
	f.now = f.now.Add(time.Minute)
	f.transfer(t, 0, 2, "2", effective)
	checkCosts := func(wantA, wantB, wantC string) {
		t.Helper()
		got, err := f.service.AccountGains(ctx, []domain.AccountID{f.accounts[0].Account.ID, f.accounts[1].Account.ID, f.accounts[2].Account.ID})
		if err != nil || len(got) != 3 {
			t.Fatalf("account gains %+v, %v", got, err)
		}
		for index, want := range []string{wantA, wantB, wantC} {
			if !got[index].Available || got[index].TotalCost == nil || got[index].TotalCost.Amount != want {
				t.Fatalf("account %d base cost %+v, want %s", index, got[index], want)
			}
		}
	}
	checkCosts("140", "60", "140")
	f.now = f.now.Add(time.Minute)
	buy.Gross = mustMoney(t, "30", "USD")
	if _, err := f.service.FixChange(ctx, original.Activity.ID, buy); err != nil {
		t.Fatal(err)
	}
	checkCosts("180", "60", "180")
	f.now = f.now.Add(time.Minute)
	sale, err := f.service.RecordChange(ctx, domain.TradeInput{HouseholdID: f.boot.Household.ID, Side: domain.TradeSell, SettlementAccountID: f.accounts[2].Account.ID,
		HoldingID: f.holdings[2].ID, InstrumentID: f.instrument.ID, Quantity: mustQuantity(t, "1"), Gross: mustMoney(t, "15", "USD"), EffectiveAt: f.now})
	if err != nil {
		t.Fatal(err)
	}
	checkCosts("180", "60", "90")
	f.now = f.now.Add(time.Minute)
	if _, err := f.service.UndoChange(ctx, sale.Activity.ID); err != nil {
		t.Fatal(err)
	}
	checkCosts("180", "60", "180")
	f.now = f.now.Add(time.Minute)
	back := f.transfer(t, 2, 0, "2", f.now)
	checkCosts("360", "60", "0")
	f.now = f.now.Add(time.Minute)
	if _, err := f.service.UndoChange(ctx, back.Activity.ID); err != nil {
		t.Fatal(err)
	}
	checkCosts("180", "60", "180")
}
