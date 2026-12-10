package application

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture/repos"
)

func historicalInsertionFixture(t *testing.T) (context.Context, *Service, *sqlite.Repository, *sqlite.DB, Bootstrap, func(time.Time)) {
	t.Helper()
	ctx := context.Background()
	db, err := sqlite.Open(t.TempDir() + "/insertion.db")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	repo := repos.New(db)
	s := NewService(repo)
	now := time.Date(2026, 9, 25, 12, 0, 0, 0, time.UTC)
	s.setClock(func() time.Time { return now })
	if err := s.completeBaselineFixture(ctx, OnboardingInput{HouseholdName: "Family", BaseCurrency: "CNY", MemberNames: []string{"Owner"}}); err != nil {
		t.Fatal(err)
	}
	boot, err := s.Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	return ctx, s, repo, db, boot, func(next time.Time) { now = next }
}

func historicalInsertionTime(day int) time.Time {
	return time.Date(2026, 9, day, 12, 0, 0, 0, time.UTC)
}

func TestDatedAppendUsesCurrentProjectionAndKeepsEffectiveTime(t *testing.T) {
	t.Parallel()
	ctx, s, repo, _, boot, setNow := historicalInsertionFixture(t)
	account, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "1000", OwnerIDs: []domain.MemberID{boot.Members[0].ID}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	now := historicalInsertionTime(29)
	setNow(now)
	change := domain.MoneyAddedInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, Amount: mustMoney(t, "100", "CNY"), Reason: domain.ReasonIncome, EffectiveAt: now.Add(-2 * time.Second)}
	if _, err := s.RecordChange(ctx, change); err != nil {
		t.Fatal(err)
	}
	change.EffectiveAt = now.Add(-time.Second)
	state, err := s.changeState(ctx)
	if err != nil {
		t.Fatal(err)
	}
	preview, appendCommit, err := s.prepareRecordedChange(ctx, state, change, true, true)
	if err != nil || len(appendCommit.Replay) != 0 || len(preview.Review) != 1 || preview.Review[0].Before != "1100" || preview.Review[0].After != "1200" {
		t.Fatalf("dated append should use the current balance without replay: %+v %+v %v", preview, appendCommit.Replay, err)
	}
	stored, err := s.RecordChange(ctx, change)
	if err != nil || !stored.Activity.EffectiveAt.Equal(change.EffectiveAt) {
		t.Fatalf("dated append changed the effective time: %+v %v", stored, err)
	}
	state, err = s.changeState(ctx)
	if err != nil || state.Accounts[account.Account.ID].Current.CanonicalAmount() != "1200" {
		t.Fatalf("dated append did not persist the reviewed balance: %+v %v", state, err)
	}
	if safe, err := repo.CanAppendRecordedChange(ctx, boot.Household.ID, change.EffectiveAt); err != nil || safe {
		t.Fatalf("an activity at the same time must use the history path: safe=%v, err=%v", safe, err)
	}
}

func TestDatedEntryUsesActualActivityOrderWithLegacyOffsets(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name          string
		earlierCredit bool
	}{
		{name: "later deposit cannot fund backdated expense"},
		{name: "tail expense uses both deposits", earlierCredit: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx, s, repo, db, boot, setNow := historicalInsertionFixture(t)
			account, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "0", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID}})
			if err != nil {
				t.Fatal(err)
			}
			if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
				t.Fatal(err)
			}
			noon := historicalInsertionTime(29)
			deposit := domain.MoneyAddedInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, Amount: mustMoney(t, "10", "CNY"), Reason: domain.ReasonIncome, EffectiveAt: noon.Add(-30 * time.Minute)}
			if tc.earlierCredit {
				setNow(deposit.EffectiveAt)
				if _, err := s.RecordChange(ctx, deposit); err != nil {
					t.Fatal(err)
				}
			}
			deposit.Amount, deposit.EffectiveAt = mustMoney(t, "100", "CNY"), noon.Add(30*time.Minute)
			setNow(deposit.EffectiveAt)
			posted, err := s.RecordChange(ctx, deposit)
			if err != nil {
				t.Fatal(err)
			}
			const legacyTime = "2026-09-29T08:30:00-04:00"
			if _, err := db.SQL.ExecContext(ctx, `UPDATE activities SET effective_at = ?, created_at = ? WHERE id = ?`, legacyTime, legacyTime, posted.Activity.ID.String()); err != nil {
				t.Fatal(err)
			}
			if _, err := db.SQL.ExecContext(ctx, `UPDATE account_values SET effective_at = ?, created_at = ? WHERE activity_effect_id = ?`, legacyTime, legacyTime, posted.Effects[0].ID.String()); err != nil {
				t.Fatal(err)
			}
			setNow(noon.Add(2 * time.Hour))
			expense := domain.MoneyRemovedInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, Amount: mustMoney(t, "50", "CNY"), Reason: domain.ReasonExpense, EffectiveAt: noon}
			if tc.earlierCredit {
				expense.EffectiveAt = noon.Add(time.Hour)
				preview, _, err := s.PreviewChangeGuarded(ctx, expense)
				if err != nil || len(preview.Review) != 1 || preview.Review[0].Before != "110" || preview.Review[0].After != "60" {
					t.Fatalf("tail expense should see both deposits: %+v, %v", preview.Review, err)
				}
				settled, err := s.RecordChange(ctx, expense)
				if err != nil || !settled.Activity.EffectiveAt.Equal(expense.EffectiveAt) || len(settled.Resulting) != 1 || settled.Resulting[0].Amount != "60" {
					t.Fatalf("tail expense should retain its time and amount: %+v, %v", settled, err)
				}
				activities, err := repo.ListActivitiesUntil(ctx, boot.Household.ID, noon.Add(2*time.Hour))
				if err != nil || len(activities) != 3 || !activities[0].EffectiveAt.Equal(noon.Add(-30*time.Minute)) || activities[1].ID != posted.Activity.ID || activities[2].ID != settled.Activity.ID {
					t.Fatalf("replay order differs from actual instants: %+v, %v", activities, err)
				}
				return
			}
			assertInsufficient := func(operation string, err error) {
				t.Helper()
				var problem *domain.Error
				if !errors.As(err, &problem) || problem.Code != domain.ErrInsufficientBalance {
					t.Fatalf("%s should reject using the later deposit: %v", operation, err)
				}
			}
			_, _, err = s.PreviewChangeGuarded(ctx, expense)
			assertInsufficient("guarded preview", err)
			_, err = s.RecordChange(ctx, expense)
			assertInsufficient("record", err)
			beforeDeposit, err := repo.ListActivitiesUntil(ctx, boot.Household.ID, noon)
			if err != nil || len(beforeDeposit) != 0 {
				t.Fatalf("cutoff included the later offset activity: %+v, %v", beforeDeposit, err)
			}
			activities, err := repo.ListActivitiesUntil(ctx, boot.Household.ID, noon.Add(2*time.Hour))
			if err != nil || len(activities) != 1 || activities[0].ID != posted.Activity.ID {
				t.Fatalf("rejected expense changed the ledger: %+v, %v", activities, err)
			}
			state, err := s.changeState(ctx)
			if err != nil || state.Accounts[account.Account.ID].Current.CanonicalAmount() != "100" {
				t.Fatalf("rejected expense changed the balance: %+v, %v", state.Accounts[account.Account.ID], err)
			}
		})
	}
}

func TestBackdatedSellUsesQuantityAtItsDateThenChecksLaterSales(t *testing.T) {
	t.Parallel()
	ctx, s, repo, db, boot, setNow := historicalInsertionFixture(t)
	account, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Broker", AccountType: "brokerage", BalanceSheetRole: "asset", TrackingMode: "holdings", DefaultCurrency: "CNY", IncludeInNetWorth: true, IncludeInPortfolio: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.fixtureAppendAccountCashValue(ctx, account.Account.ID, "1000", "CNY", "2026-09-25"); err != nil {
		t.Fatal(err)
	}
	instrument, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Fund", Type: "etf", QuoteCurrency: "CNY", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	holding, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: account.Account.ID.String(), InstrumentID: instrument.ID.String(), Quantity: "0"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	setNow(historicalInsertionTime(29))
	trade := domain.TradeInput{HouseholdID: boot.Household.ID, Side: domain.TradeBuy, SettlementAccountID: account.Account.ID, HoldingID: holding.ID, InstrumentID: instrument.ID, Quantity: mustQuantity(t, "10"), Gross: mustMoney(t, "100", "CNY"), EffectiveAt: historicalInsertionTime(26)}
	if _, err := s.RecordChange(ctx, trade); err != nil {
		t.Fatal(err)
	}
	trade.Side, trade.Gross, trade.EffectiveAt = domain.TradeSell, mustMoney(t, "120", "CNY"), historicalInsertionTime(28)
	if _, err := s.RecordChange(ctx, trade); err != nil {
		t.Fatal(err)
	}
	trade.Quantity, trade.Gross, trade.EffectiveAt = mustQuantity(t, "4"), mustMoney(t, "48", "CNY"), historicalInsertionTime(27)

	// The holding is empty today but had ten units at the proposed sale date.
	// The insertion must reach replay and reject the later negative end state.
	if _, err := s.PreviewChange(ctx, trade); err == nil {
		t.Fatal("backdated sell invalidating the later full sale was previewed")
	} else if domainErr, ok := err.(*domain.Error); !ok || domainErr.Code != domain.ErrInvalidChange {
		t.Fatalf("preview rejected before checking later replay: %v", err)
	}
	var before, after int
	if err := db.SQL.QueryRow("SELECT COUNT(*) FROM activities").Scan(&before); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RecordChange(ctx, trade); err == nil {
		t.Fatal("backdated sell invalidating the later full sale was written")
	} else if domainErr, ok := err.(*domain.Error); !ok || domainErr.Code != domain.ErrInvalidChange {
		t.Fatalf("record returned unexpected error: %v", err)
	}
	if err := db.SQL.QueryRow("SELECT COUNT(*) FROM activities").Scan(&after); err != nil {
		t.Fatal(err)
	}
	if after != before {
		t.Fatalf("failed insertion wrote an activity: before=%d after=%d", before, after)
	}
	snapshot, err := repo.ReadPortfolioSnapshot(ctx, domain.AccountFilter{IncludeArchived: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(snapshot.Holdings) != 1 || snapshot.Holdings[0].Quantity.String() != "0" {
		t.Fatalf("failed insertion changed current holding: %+v", snapshot.Holdings)
	}
}

func TestBackdatedEntryPreservesLaterAbsoluteValue(t *testing.T) {
	t.Parallel()
	ctx, s, repo, _, boot, setNow := historicalInsertionFixture(t)
	account, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "1000", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	setNow(historicalInsertionTime(29))
	if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, Amount: mustMoney(t, "100", "CNY"), Reason: domain.ReasonIncome, EffectiveAt: historicalInsertionTime(26)}); err != nil {
		t.Fatal(err)
	}
	observation, err := s.RecordChange(ctx, domain.ValueUpdateInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, NewValue: mustMoney(t, "1200", "CNY"), Reason: domain.ReasonReconciliation, EffectiveAt: historicalInsertionTime(28)})
	if err != nil {
		t.Fatal(err)
	}
	inserted, err := s.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, Amount: mustMoney(t, "80", "CNY"), Reason: domain.ReasonIncome, EffectiveAt: historicalInsertionTime(27)})
	if err != nil || len(inserted.Resulting) != 1 || inserted.Resulting[0].Amount != "1180" {
		t.Fatalf("inserted entry has wrong at-date result: %+v %v", inserted.Resulting, err)
	}
	live, err := s.Overview(ctx, domain.AccountFilter{})
	if err != nil || live.NetWorth.String() != "1200" {
		t.Fatalf("later absolute value moved: %+v %v", live.NetWorth, err)
	}
	events, err := repo.ListActivitiesUntil(ctx, boot.Household.ID, historicalInsertionTime(29))
	if err != nil || len(events) != 3 || events[2].ID != observation.Activity.ID || events[2].Effects[0].Money.CanonicalAmount() != "20" {
		t.Fatalf("later observation projection did not adjust: %+v %v", events, err)
	}
	raw, err := repo.Activity(ctx, boot.Household.ID, observation.Activity.ID)
	if err != nil || raw.Effects[0].Money.CanonicalAmount() != "100" {
		t.Fatalf("original observation was changed: %+v %v", raw.Effects, err)
	}
}

func TestBackdatedExpenseUsesEarlierBalanceAndKeepsLaterObservation(t *testing.T) {
	t.Parallel()
	ctx, s, repo, _, boot, setNow := historicalInsertionFixture(t)
	account, err := s.fixtureCreateAccount(ctx, AccountInput{Name: "Bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "100", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	setNow(historicalInsertionTime(29))
	observation, err := s.RecordChange(ctx, domain.ValueUpdateInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, NewValue: mustMoney(t, "200", "CNY"), Reason: domain.ReasonReconciliation, EffectiveAt: historicalInsertionTime(27)})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.RecordChange(ctx, domain.MoneyRemovedInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, Amount: mustMoney(t, "190", "CNY"), Reason: domain.ReasonExpense, EffectiveAt: historicalInsertionTime(28)}); err != nil {
		t.Fatal(err)
	}
	backdated := domain.MoneyRemovedInput{HouseholdID: boot.Household.ID, AccountID: account.Account.ID, Amount: mustMoney(t, "50", "CNY"), Reason: domain.ReasonExpense, EffectiveAt: historicalInsertionTime(26)}
	preview, err := s.PreviewChange(ctx, backdated)
	if err != nil || len(preview.Resulting) != 1 || preview.Resulting[0].Amount != "50" {
		t.Fatalf("backdated expense preview should use earlier 100 balance: %+v %v", preview.Resulting, err)
	}
	if len(preview.Review) != 1 || preview.Review[0].Before != "100" || preview.Review[0].Delta != "-50" || preview.Review[0].After != "50" {
		t.Fatalf("backdated review must show 100 − 50 → 50 at the effective date: %+v", preview.Review)
	}
	inserted, err := s.RecordChange(ctx, backdated)
	if err != nil || len(inserted.Resulting) != 1 || inserted.Resulting[0].Amount != "50" {
		t.Fatalf("backdated expense was not inserted: %+v %v", inserted.Resulting, err)
	}
	live, err := s.Overview(ctx, domain.AccountFilter{})
	if err != nil || live.NetWorth.String() != "10" {
		t.Fatalf("later observed balance and expense changed: %+v %v", live.NetWorth, err)
	}
	events, err := repo.ListActivitiesUntil(ctx, boot.Household.ID, historicalInsertionTime(29))
	if err != nil || len(events) != 3 || events[1].ID != observation.Activity.ID || events[1].Effects[0].Money.CanonicalAmount() != "150" {
		t.Fatalf("later absolute observation did not absorb backdated expense: %+v %v", events, err)
	}
}
