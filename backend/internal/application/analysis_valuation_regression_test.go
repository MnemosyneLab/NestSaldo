package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
)

func TestAnalysisAcceptsOnlyMisclassifiedDomesticCash(t *testing.T) {
	t.Parallel()
	household := &domain.Household{ID: domain.NewHouseholdID(), BaseCurrency: "CNY"}
	account := analysisAccount(household.ID, "CNY", domain.TrackingHoldings, domain.RoleAsset)
	coverage, quantity := snapshotHistoryCoverageMissingReason, snapshotHoldingAmountMissingReason
	legacyCash := analysisItem(t, account.ID, "CNY", "100", "100", nil, nil, "", "")
	legacyCash.Complete, legacyCash.MissingReason = false, &coverage
	endingCash := analysisItem(t, account.ID, "CNY", "120", "120", nil, nil, "", "")
	endingCash.Complete, endingCash.MissingReason = false, &coverage
	foreignCash := analysisItem(t, account.ID, "SGD", "20", "100", nil, nil, "", "carried-fx")
	foreignCash.Complete, foreignCash.MissingReason = false, &coverage
	unpricedCash := domain.DailyValuationSnapshotItem{
		AccountID: account.ID, NativeCurrency: "SGD", NativeAmount: "20",
	}
	unpricedID, unpricedHolding := domain.NewInstrumentID(), domain.NewHoldingID()
	unknownQtyID, unknownQtyHolding := domain.NewInstrumentID(), domain.NewHoldingID()
	unpriced := domain.DailyValuationSnapshotItem{
		AccountID: account.ID, NativeCurrency: "CNY", InstrumentID: &unpricedID, HoldingID: &unpricedHolding,
	}
	unknownQty := analysisItem(t, account.ID, "CNY", "30", "30", &unknownQtyHolding, &unknownQtyID, "old-price", "")
	unknownQty.Complete, unknownQty.MissingReason = false, &quantity
	previous := analysisSnapshot("2026-08-01", legacyCash, foreignCash, unpriced, unknownQty)
	current := analysisSnapshot("2026-08-02", endingCash, unpricedCash, unpriced, unknownQty)
	previous.Complete, current.Complete = false, false
	activityID := domain.NewActivityID()
	activity := domain.Activity{
		ID: activityID, Kind: domain.ActivityCashIn, Reason: domain.ReasonOther,
		EffectiveAt: time.Date(2026, 8, 2, 12, 0, 0, 0, time.UTC), EffectiveLocalDate: "2026-08-02",
		Effects: []domain.ActivityEffect{analysisEffect(t, activityID, 1, account.ID, "20", "CNY", domain.EffectAdded, domain.EffectTargetAccountCash, domain.ClassificationExternalInflow)},
	}
	origin := analysisOrigin(t, household.ID, "UTC")
	input := AnalysisInputs{
		Origin: origin, Portfolio: domain.PortfolioSnapshot{Origin: &origin, Household: household, Accounts: []domain.AccountRecord{{Account: account}}},
		Snapshots: []domain.DailyValuationSnapshot{previous, current}, Activities: []domain.Activity{activity},
	}
	result, err := ComputeAnalysis(input, analysisBaseQuery(domain.ValuationBase))
	if err != nil {
		t.Fatal(err)
	}
	domestic := analysisFindDay(t, result, domain.ComponentID{AccountID: account.ID, Currency: "CNY", Cash: true})
	if domestic.Status != domain.CompletenessOK || domestic.ValuationMissing ||
		domestic.BeginningValue.CanonicalAmount() != "100" || domestic.EndingValue.CanonicalAmount() != "120" ||
		analysisBucket(domestic, domain.BucketExternalFlow).String() != "20" ||
		domestic.ReturnAmount == nil || domestic.ReturnAmount.CanonicalAmount() != "0" {
		t.Fatalf("domestic cash was not included in analysis: %+v", domestic)
	}
	for _, component := range []domain.ComponentID{
		{AccountID: account.ID, Currency: "SGD", Cash: true},
		{AccountID: account.ID, InstrumentID: &unpricedID, HoldingID: &unpricedHolding},
		{AccountID: account.ID, InstrumentID: &unknownQtyID, HoldingID: &unknownQtyHolding},
	} {
		missing := analysisFindDay(t, result, component)
		if !missing.ValuationMissing || missing.Status == domain.CompletenessOK || missing.ReturnAmount != nil {
			t.Fatalf("missing input accepted as complete: %+v", missing)
		}
	}
}

func TestAnalysisStartingPointUsesSelectedFXProvider(t *testing.T) {
	t.Parallel()
	for _, competing := range []bool{false, true} {
		name := "single provider"
		if competing {
			name = "competing providers"
		}
		t.Run(name, func(t *testing.T) {
			ctx := t.Context()
			s, db, owner, now := overviewFixture(t)
			account := overviewAccount(t, s, owner, "USD cash", "bank_account", "asset", "balance", "USD", "100")
			if _, err := s.fixtureSetFXPreference(ctx, "USD", "CNY", "provider"); err != nil {
				t.Fatal(err)
			}
			if err := s.SetStoredFXProvider("provider-a"); err != nil {
				t.Fatal(err)
			}
			origin, err := s.CaptureSyntheticOrigin(ctx, "UTC")
			if err != nil {
				t.Fatal(err)
			}
			repo := s.repository.(*sqlite.Repository)
			for _, provider := range []struct {
				key, rate string
				hour      int
			}{
				{"provider-a", "7", 10}, {"provider-b", "8", 11},
			} {
				if provider.key == "provider-b" && !competing {
					continue
				}
				observations := make([]sqlite.FXHistoryObservation, 0, 3)
				for day := -1; day <= 1; day++ {
					// The competing quote probes the opening selector only.
					// Subsequent closes and the cash flow have one daily rate.
					if provider.key == "provider-b" && day >= 0 {
						continue
					}
					at := origin.StartedAt.AddDate(0, 0, day).Truncate(24 * time.Hour).Add(time.Duration(provider.hour) * time.Hour)
					observations = append(observations, sqlite.FXHistoryObservation{
						MarketDate: at.Format(time.DateOnly), Rate: provider.rate, BaseCurrency: "USD", QuoteCurrency: "CNY",
						Kind: "daily_reference", ValueEffectiveAt: at, TimestampBasis: "date_label",
					})
				}
				if _, err := repo.CommitFXHistory(ctx, sqlite.FXHistoryCommit{
					HouseholdID: origin.HouseholdID, ProviderKey: provider.key, BaseCurrency: "USD", QuoteCurrency: "CNY",
					Status: "mapped", SourcePolicy: "fixture-v1", FetchedAt: *now, Observations: observations,
				}); err != nil {
					t.Fatal(err)
				}
			}
			// An activity on the origin day belongs in that day's close only.
			*now = origin.StartedAt.Add(time.Hour)
			if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{
				HouseholdID: origin.HouseholdID, AccountID: account.Account.ID, Amount: mustMoney(t, "10", "USD"),
				Reason: domain.ReasonOther, EffectiveAt: *now,
			}); err != nil {
				t.Fatal(err)
			}
			*now = origin.StartedAt.AddDate(0, 0, 2)
			if _, err := s.RebuildHistoricalSnapshots(ctx, "2026-08-01", "2026-08-02"); err != nil {
				t.Fatal(err)
			}
			// The published closes are ready. Opening-basis calculation must
			// work without writing a fabricated predecessor or any ledger data.
			if _, err := db.SQL.ExecContext(ctx, "PRAGMA query_only=ON"); err != nil {
				t.Fatal(err)
			}
			for _, tc := range []struct{ date, opening, change string }{
				{"2026-08-01", "700", "70"}, {"2026-08-02", "770", "0"},
			} {
				query := analysisBaseQuery(domain.ValuationBase)
				query.From, query.To = tc.date, tc.date
				asset, err := s.AssetChange(ctx, query)
				if err != nil {
					t.Fatal(err)
				}
				if asset.Status != domain.CompletenessOK || asset.Summary.BeginningValue == nil ||
					asset.Summary.BeginningValue.CanonicalAmount() != tc.opening || asset.Summary.Change == nil ||
					asset.Summary.Change.CanonicalAmount() != tc.change {
					t.Errorf("%s asset summary: %+v (status %s)", tc.date, asset.Summary, asset.Status)
				}
				returns, err := s.ReturnDay(ctx, query, tc.date)
				if err != nil {
					t.Fatal(err)
				}
				if returns.AmountStatus != ReturnAmountComplete || returns.BeginningInvestedValue == nil ||
					returns.BeginningInvestedValue.CanonicalAmount() != tc.opening || returns.ReturnAmount == nil ||
					returns.ReturnAmount.CanonicalAmount() != "0" {
					t.Errorf("%s return result: %+v", tc.date, returns)
				}
			}
			snapshots, err := repo.ListDailyValuationSnapshots(ctx, origin.HouseholdID, time.Time{}, time.Time{})
			if err != nil || len(snapshots) != 2 || snapshots[0].LocalDate != "2026-08-01" || snapshots[1].LocalDate != "2026-08-02" {
				t.Fatalf("expected only real closes: %+v, %v", snapshots, err)
			}
		})
	}
}
