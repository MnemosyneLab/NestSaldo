package history_test

import (
	"context"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/holding"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/instrument"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

type fixture struct {
	app          *application.Service
	service      *history.Service
	checkingID   string
	savingsID    string
	brokerageID  string
	brokerage2ID string
	cardID       string
	instrumentID string
}

func newFixture(t *testing.T) fixture {
	t.Helper()
	app := apitest.NewService(t)
	ctx := context.Background()
	if err := household.NewService(app).CompleteOnboarding(ctx, household.CompleteOnboardingRequest{
		HouseholdName: "H", BaseCurrency: "USD", MemberNames: []string{"Alice"}, Timezone: "UTC",
	}); err != nil {
		t.Fatalf("CompleteOnboarding: %v", err)
	}
	bootstrap, err := household.NewService(app).Bootstrap(ctx)
	if err != nil {
		t.Fatalf("Bootstrap: %v", err)
	}
	memberID := bootstrap.Members[0].ID
	accountService := account.NewService(app)
	create := func(name, primary, secondary, mode string, includeInPortfolio bool, initial string) string {
		record, err := accountService.CreateAccount(ctx, account.CreateAccountRequest{
			Name: name, AccountType: primary, BalanceSheetRole: secondary, TrackingMode: mode,
			DefaultCurrency: "USD", IncludeInNetWorth: true, IncludeInPortfolio: includeInPortfolio,
			OwnerIDs: []string{memberID}, InitialAmount: initial,
		})
		if err != nil {
			t.Fatalf("CreateAccount(%s): %v", name, err)
		}
		return record.Account.ID
	}
	checkingID := create("Checking", "bank_account", "asset", "balance", false, "0")
	savingsID := create("Savings", "bank_account", "asset", "balance", false, "0")
	brokerageID := create("Brokerage", "brokerage", "asset", "holdings", true, "")
	brokerage2ID := create("Brokerage2", "brokerage", "asset", "holdings", true, "")
	cardID := create("Card", "credit_card", "liability", "balance", false, "0")

	instrumentDTO, err := instrument.NewService(app).CreateInstrument(ctx, instrument.InstrumentRequest{
		Name: "NVIDIA", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual",
	})
	if err != nil {
		t.Fatalf("CreateInstrument: %v", err)
	}

	return fixture{
		app: app, service: history.NewService(app), checkingID: checkingID, savingsID: savingsID,
		brokerageID: brokerageID, brokerage2ID: brokerage2ID, cardID: cardID, instrumentID: instrumentDTO.ID,
	}
}

func TestHistoryOriginStartedByOnboarding(t *testing.T) {
	fx := newFixture(t)
	origin, err := fx.service.HistoryOrigin(context.Background())
	if err != nil {
		t.Fatalf("HistoryOrigin: %v", err)
	}
	if origin == nil || origin.Timezone != "UTC" {
		t.Fatalf("origin = %+v, want UTC", origin)
	}
}

// TestChangeCommandUnionRoundTripsEveryKind verifies that the
// HistoryService change-command union round-trips every change kind
// currently supported by domain.PreviewChange. It exercises all eleven
// domain.PreviewChange input kinds through history.Service.RecordChange.
func TestChangeCommandUnionRoundTripsEveryKind(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()

	record := func(name string, request history.ChangeCommandRequest) history.ChangeCommandRequest {
		preview, err := fx.service.RecordChange(ctx, request)
		if err != nil {
			t.Fatalf("RecordChange(%s): %v", name, err)
		}
		if preview.Activity.ID == "" {
			t.Fatalf("RecordChange(%s): empty activity ID in result", name)
		}
		encoded, err := jsoncodec.Marshal(preview)
		if err != nil {
			t.Fatalf("RecordChange(%s): jsoncodec.Marshal(ChangePreviewDTO): %v", name, err)
		}
		var decoded map[string]any
		if err := jsoncodec.Unmarshal(encoded, &decoded); err != nil {
			t.Fatalf("RecordChange(%s): jsoncodec.Unmarshal: %v", name, err)
		}
		if len(decoded) == 0 {
			t.Fatalf("RecordChange(%s): DTO round-trip produced an empty object", name)
		}
		return request
	}

	record("money_added", history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "1000", Currency: "USD", Reason: "contribution",
	})
	record("money_removed", history.ChangeCommandRequest{
		Kind: history.ChangeMoneyRemoved, AccountID: fx.checkingID, Amount: "200", Currency: "USD", Reason: "expense",
	})
	record("value_update", history.ChangeCommandRequest{
		Kind: history.ChangeValueUpdate, AccountID: fx.checkingID, NewValue: "900", NewValueCurrency: "USD", Reason: "reconciliation",
	})
	record("cash_transfer", history.ChangeCommandRequest{
		Kind: history.ChangeCashTransfer, FromAccountID: fx.checkingID, ToAccountID: fx.savingsID,
		Sent: "300", SentCurrency: "USD", Received: "300", ReceivedCurrency: "USD",
	})
	record("money_added_brokerage_cash", history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.brokerageID, Amount: "5000", Currency: "USD", Reason: "contribution",
	})
	record("fx_conversion", history.ChangeCommandRequest{
		Kind: history.ChangeFXConversion, AccountID: fx.brokerageID,
		Sold: "1000", SoldCurrency: "USD", Bought: "920", BoughtCurrency: "EUR",
	})
	tradePreview, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeTrade, SettlementAccountID: fx.brokerageID, InstrumentID: fx.instrumentID,
		Side: "buy", Quantity: "10", Gross: "1000", GrossCurrency: "USD", Fee: "5", FeeCurrency: "USD",
	})
	if err != nil {
		t.Fatalf("RecordChange(trade): %v", err)
	}
	if tradePreview.Activity.TradeDetail == nil {
		t.Fatalf("trade activity has no TradeDetail: %+v", tradePreview.Activity)
	}
	holdingAID := tradePreview.Activity.TradeDetail.HoldingID

	dividendPreview, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeCashDividend, HoldingID: holdingAID, Amount: "15", Currency: "USD",
	})
	if err != nil {
		t.Fatalf("RecordChange(cash_dividend): %v", err)
	}
	if dividendPreview.Activity.DividendDetail == nil || dividendPreview.Activity.DividendDetail.HoldingID != holdingAID {
		t.Fatalf("dividend activity has no DividendDetail: %+v", dividendPreview.Activity)
	}

	holdingBDTO, err := holding.NewService(fx.app).CreateHolding(ctx, holding.CreateHoldingRequest{
		AccountID: fx.brokerage2ID, InstrumentID: fx.instrumentID, Quantity: "0",
	})
	if err != nil {
		t.Fatalf("CreateHolding (second holding, zero quantity): %v", err)
	}

	record("position_transfer", history.ChangeCommandRequest{
		Kind: history.ChangePositionTransfer, FromHoldingID: holdingAID, ToHoldingID: holdingBDTO.ID, Quantity: "3",
	})
	record("position_adjustment", history.ChangeCommandRequest{
		Kind: history.ChangePositionAdjustment, HoldingID: holdingBDTO.ID, Quantity: "2", Added: true, UnitCost: "50",
	})
	record("debt_draw", history.ChangeCommandRequest{
		Kind: history.ChangeDebtDraw, DebtAccountID: fx.cardID, CashAccountID: fx.checkingID, Principal: "300", PrincipalCurrency: "USD",
	})
	record("debt_payment", history.ChangeCommandRequest{
		Kind: history.ChangeDebtPayment, DebtAccountID: fx.cardID, CashAccountID: fx.checkingID,
		Principal: "100", PrincipalCurrency: "USD", InterestOrFee: "10", InterestOrFeeCurrency: "USD",
	})

	page, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{Limit: 100})
	activities := page.Activities
	if err != nil {
		t.Fatalf("ListActivityPage: %v", err)
	}
	// 12 recorded activities: the eleven domain.PreviewChange command kinds
	// plus one extra money_added call (funding the Brokerage cash
	// sub-ledger) needed to make the fx_conversion/trade commands valid.
	if len(activities) != 12 {
		t.Fatalf("ListActivityPage returned %d activities, want 12", len(activities))
	}
	var listedTrade *wire.ActivityDTO
	var listedDividend *wire.ActivityDTO
	for index := range activities {
		if activities[index].TradeDetail != nil {
			listedTrade = &activities[index]
		}
		if activities[index].DividendDetail != nil {
			listedDividend = &activities[index]
		}
	}
	if listedTrade == nil || listedTrade.TradeDetail.HoldingID != holdingAID {
		t.Fatalf("ListActivityPage omitted TradeDetail on the buy: %+v", activities)
	}
	if listedDividend == nil || listedDividend.DividendDetail.HoldingID != holdingAID {
		t.Fatalf("ListActivityPage omitted DividendDetail: %+v", activities)
	}
}

func TestPreviewChangeDoesNotCommit(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	preview, err := fx.service.PreviewChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "1000", Currency: "USD", Reason: "contribution",
	})
	if err != nil {
		t.Fatalf("PreviewChange: %v", err)
	}
	if want := (wire.EndpointChangeDTO{Target: "account_value", AccountID: fx.checkingID, AccountName: "Checking", Currency: "USD", Before: "0", Delta: "1000", After: "1000"}); len(preview.Review) != 1 || preview.Review[0] != want {
		t.Fatalf("Review = %+v, want %+v", preview.Review, want)
	}
	page, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{Limit: 100})
	activities := page.Activities
	if err != nil {
		t.Fatalf("ListActivityPage: %v", err)
	}
	if len(activities) != 0 {
		t.Fatalf("PreviewChange committed %d activities, want 0", len(activities))
	}
}

func TestPreviewChangeReviewsBothSidesAndExactDeltas(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	fund := func(id string) {
		t.Helper()
		if _, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{Kind: history.ChangeMoneyAdded, AccountID: id, Amount: "1000", Currency: "USD", Reason: "contribution"}); err != nil {
			t.Fatal(err)
		}
	}
	fund(fx.checkingID)
	fund(fx.brokerageID)
	tests := []struct {
		name    string
		request history.ChangeCommandRequest
		want    []wire.EndpointChangeDTO
	}{
		{"transfer with fee", history.ChangeCommandRequest{Kind: history.ChangeCashTransfer, FromAccountID: fx.checkingID, ToAccountID: fx.savingsID, Sent: "50", SentCurrency: "USD", Received: "50", ReceivedCurrency: "USD", Fee: "1.0025", FeeCurrency: "USD"}, []wire.EndpointChangeDTO{
			{Target: "account_value", AccountID: fx.checkingID, AccountName: "Checking", Currency: "USD", Before: "1000", Delta: "-51.0025", After: "948.9975"},
			{Target: "account_value", AccountID: fx.savingsID, AccountName: "Savings", Currency: "USD", Before: "0", Delta: "50", After: "50"},
		}},
		{"currency conversion", history.ChangeCommandRequest{Kind: history.ChangeFXConversion, AccountID: fx.brokerageID, Sold: "100", SoldCurrency: "USD", Bought: "90", BoughtCurrency: "EUR"}, []wire.EndpointChangeDTO{
			{Target: "account_cash", AccountID: fx.brokerageID, AccountName: "Brokerage", Currency: "USD", Before: "1000", Delta: "-100", After: "900"},
			{Target: "account_cash", AccountID: fx.brokerageID, AccountName: "Brokerage", Currency: "EUR", Before: "0", Delta: "90", After: "90"},
		}},
		{"first buy", history.ChangeCommandRequest{Kind: history.ChangeTrade, SettlementAccountID: fx.brokerageID, InstrumentID: fx.instrumentID, Side: "buy", Quantity: "0.125", Gross: "25", GrossCurrency: "USD", Fee: "1", FeeCurrency: "USD"}, []wire.EndpointChangeDTO{
			{Target: "account_cash", AccountID: fx.brokerageID, AccountName: "Brokerage", Currency: "USD", Before: "1000", Delta: "-26", After: "974"},
			{Target: "holding_quantity", AccountID: fx.brokerageID, AccountName: "Brokerage", Instrument: "NVIDIA", Before: "0", Delta: "0.125", After: "0.125"},
		}},
		{"liability", history.ChangeCommandRequest{Kind: history.ChangeMoneyAdded, AccountID: fx.cardID, Amount: "12.34", Currency: "USD", Reason: "card_purchase"}, []wire.EndpointChangeDTO{
			{Target: "account_value", AccountID: fx.cardID, AccountName: "Card", Currency: "USD", Before: "0", Delta: "-12.34", After: "-12.34"},
		}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			preview, err := fx.service.PreviewChange(ctx, tt.request)
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(preview.Review, tt.want) {
				t.Fatalf("Review = %+v, want %+v", preview.Review, tt.want)
			}
		})
	}
}

func TestUndoChange(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	recorded, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "1000", Currency: "USD", Reason: "contribution",
	})
	if err != nil {
		t.Fatalf("RecordChange: %v", err)
	}
	undone, err := fx.service.UndoChange(ctx, recorded.Activity.ID)
	if err != nil {
		t.Fatalf("UndoChange: %v", err)
	}
	if undone.Activity.Kind != "reversal" {
		t.Fatalf("undone.Activity.Kind = %q, want reversal", undone.Activity.Kind)
	}
	if undone.Activity.ReversesActivityID == nil || *undone.Activity.ReversesActivityID != recorded.Activity.ID {
		t.Fatalf("undone.Activity.ReversesActivityID = %v, want %q", undone.Activity.ReversesActivityID, recorded.Activity.ID)
	}
	loaded, err := fx.service.Activity(ctx, recorded.Activity.ID)
	if err != nil {
		t.Fatalf("Activity(original): %v", err)
	}
	if loaded.ID != recorded.Activity.ID || len(loaded.Effects) != 1 || loaded.Effects[0].AccountID == nil || *loaded.Effects[0].AccountID != fx.checkingID {
		t.Fatalf("Activity(original) = %+v, want the original activity with its Checking effect", loaded)
	}
	_, err = fx.service.UndoChange(ctx, recorded.Activity.ID)
	if err == nil {
		t.Fatal("second UndoChange on the same activity should fail")
	}
	wireErr, ok := apierror.Parse(err.Error())
	if !ok || wireErr.Code != "already_undone" {
		t.Fatalf("err = %v, want already_undone", err)
	}
}

func TestFixChangeReplacesWithCorrectionGroup(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	recorded, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "1000", Currency: "USD", Reason: "contribution",
	})
	if err != nil {
		t.Fatalf("RecordChange: %v", err)
	}
	fixed, err := fx.service.FixChange(ctx, recorded.Activity.ID, history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "1200", Currency: "USD", Reason: "contribution",
	})
	if err != nil {
		t.Fatalf("FixChange: %v", err)
	}
	if fixed.Activity.CorrectionGroupID == nil {
		t.Fatalf("fixed.Activity.CorrectionGroupID is nil, want a correction group")
	}
	if len(fixed.Resulting) != 1 || fixed.Resulting[0].Amount != "1200" {
		t.Fatalf("Resulting = %+v, want 1200", fixed.Resulting)
	}
}

func TestFixArchivedClosedTradePreservesPosition(t *testing.T) {
	fx := newFixture(t)
	ctx := t.Context()
	now := time.Now().UTC().Truncate(time.Millisecond).Add(time.Second)
	testfixture.SetClock(fx.app, func() time.Time { return now })
	record := func(request history.ChangeCommandRequest) wire.ActivityDTO {
		t.Helper()
		now = now.Add(time.Minute)
		result, err := fx.service.RecordChange(ctx, request)
		if err != nil {
			t.Fatalf("record %s: %v", request.Kind, err)
		}
		return result.Activity
	}
	record(history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.brokerageID, Amount: "1000", Currency: "USD", Reason: "contribution",
	})
	trade := history.ChangeCommandRequest{
		Kind: history.ChangeTrade, SettlementAccountID: fx.brokerageID, InstrumentID: fx.instrumentID,
		Side: "buy", Quantity: "15.5", Gross: "155", GrossCurrency: "USD",
	}
	buy := record(trade)
	trade.Side, trade.HoldingID = "sell", buy.TradeDetail.HoldingID
	sale := record(trade)
	if err := fx.app.ArchiveHolding(ctx, domain.HoldingID(trade.HoldingID), true); err != nil {
		t.Fatal(err)
	}
	assertPosition := func() {
		t.Helper()
		byAccount, err := holding.NewService(fx.app).HoldingsByAccounts(ctx, []string{fx.brokerageID})
		positions := byAccount[fx.brokerageID]
		if err != nil || len(positions) != 1 || positions[0].ID != trade.HoldingID || positions[0].ArchivedAt == nil || positions[0].Quantity != "0" {
			t.Fatalf("closed archived position changed: %+v (%v)", positions, err)
		}
	}
	list := func() []wire.ActivityDTO {
		t.Helper()
		page, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{Limit: 100})
		if err != nil {
			t.Fatal(err)
		}
		return page.Activities
	}
	before := list()
	quantityChanged := trade
	quantityChanged.Quantity = "15.25"
	scopeChanged := history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.brokerage2ID, Amount: "155", Currency: "USD", Reason: "contribution",
	}
	for _, tc := range []struct {
		name    string
		request history.ChangeCommandRequest
	}{{"quantity", quantityChanged}, {"scope", scopeChanged}} {
		t.Run(tc.name, func(t *testing.T) {
			request := tc.request
			request.MutationID = domain.NewMutationID().String()
			assertScopeRefusal := func(err error) {
				t.Helper()
				if err == nil {
					t.Fatal("a correction that reopens an archived position succeeded")
				}
				if problem, ok := apierror.Parse(err.Error()); !ok || problem.Code != string(domain.ErrArchivedTradeCorrectionScope) || problem.Field != "" {
					t.Fatalf("archived trade must report a scope refusal: %v", err)
				}
			}
			_, err := fx.service.PreviewFixChange(ctx, sale.ID, request)
			assertScopeRefusal(err)
			_, err = fx.service.FixChange(ctx, sale.ID, request)
			assertScopeRefusal(err)
			if got := list(); len(got) != len(before) {
				t.Fatalf("rejected correction wrote activities: %d → %d", len(before), len(got))
			}
			assertPosition()
		})
	}
	trade.Gross, trade.MutationID = "156.25", domain.NewMutationID().String()
	preview, err := fx.service.PreviewFixChange(ctx, sale.ID, trade)
	if err != nil || len(preview.Resulting) != 2 || preview.Resulting[0].Amount != "1001.25" || preview.Resulting[1].Quantity != "0" {
		t.Fatalf("amount-only correction preview: %+v (%v)", preview.Resulting, err)
	}
	fixed, err := fx.service.FixChange(ctx, sale.ID, trade)
	if err != nil || fixed.Activity.EffectiveAt != sale.EffectiveAt || fixed.Activity.CorrectionGroupID == nil {
		t.Fatalf("amount-only correction: %+v (%v)", fixed.Activity, err)
	}
	retry, err := fx.service.FixChange(ctx, sale.ID, trade)
	if err != nil || retry.Activity.ID != fixed.Activity.ID {
		t.Fatalf("amount-only retry: %+v (%v)", retry.Activity, err)
	}
	if after := list(); len(after) != len(before)+2 {
		t.Fatalf("one correction should append one reversal and one replacement: %d → %d", len(before), len(after))
	}
	assertPosition()
}

// TestPreviewFixChangeMatchesFixChange is a regression test for the Fix
// form's "Preview" step: it must call PreviewFixChange, not plain
// PreviewChange (which double-counts the original Activity's effect,
// since it does not know a Fix is in progress), and PreviewFixChange
// must not commit anything.
func TestPreviewFixChangeMatchesFixChange(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	recorded, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "1000", Currency: "USD", Reason: "contribution",
	})
	if err != nil {
		t.Fatalf("RecordChange: %v", err)
	}
	replacement := history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "1200", Currency: "USD", Reason: "contribution",
	}

	before, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{Limit: 100})
	if err != nil {
		t.Fatalf("ListActivityPage before preview: %v", err)
	}
	preview, err := fx.service.PreviewFixChange(ctx, recorded.Activity.ID, replacement)
	if err != nil {
		t.Fatalf("PreviewFixChange: %v", err)
	}
	if len(preview.Resulting) != 1 || preview.Resulting[0].Amount != "1200" {
		t.Fatalf("PreviewFixChange.Resulting = %+v, want 1200 (checking started at 0)", preview.Resulting)
	}
	after, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{Limit: 100})
	if err != nil {
		t.Fatalf("ListActivityPage after preview: %v", err)
	}
	if len(after.Activities) != len(before.Activities) {
		t.Fatalf("PreviewFixChange must not commit anything; activity count went from %d to %d", len(before.Activities), len(after.Activities))
	}

	fixed, err := fx.service.FixChange(ctx, recorded.Activity.ID, replacement)
	if err != nil {
		t.Fatalf("FixChange: %v", err)
	}
	if fixed.Resulting[0].Amount != preview.Resulting[0].Amount {
		t.Fatalf("FixChange.Resulting = %+v, want it to match PreviewFixChange's %+v", fixed.Resulting, preview.Resulting)
	}
}

func TestChangeCommandUnsupportedKind(t *testing.T) {
	fx := newFixture(t)
	_, err := fx.service.RecordChange(context.Background(), history.ChangeCommandRequest{Kind: "not_a_kind"})
	if err == nil {
		t.Fatal("want an error for an unsupported change kind")
	}
	wireErr, ok := apierror.Parse(err.Error())
	if !ok || wireErr.Code != "invalid_change" {
		t.Fatalf("err = %v, want invalid_change", err)
	}
}

func TestChangeCommandInvalidAccountID(t *testing.T) {
	fx := newFixture(t)
	_, err := fx.service.RecordChange(context.Background(), history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: "not-a-uuid", Amount: "1000", Currency: "USD",
	})
	wireErr, ok := apierror.Parse(err.Error())
	if !ok || wireErr.Code != "validation" {
		t.Fatalf("err = %v, want validation", err)
	}
}

func TestListActivityPageDateValidation(t *testing.T) {
	fx := newFixture(t)
	_, err := fx.service.ListActivityPage(context.Background(), history.ActivityQueryRequest{FromLocalDate: "not-a-date"})
	if err == nil {
		t.Fatal("want a validation error for a malformed date")
	}
}

func TestListActivityPageInstrumentFilter(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	if _, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.brokerageID, Amount: "5000", Currency: "USD", Reason: "contribution",
	}); err != nil {
		t.Fatalf("RecordChange(money_added): %v", err)
	}
	trade, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeTrade, SettlementAccountID: fx.brokerageID, InstrumentID: fx.instrumentID,
		Side: "buy", Quantity: "10", Gross: "1000", GrossCurrency: "USD", Fee: "0", FeeCurrency: "USD",
	})
	if err != nil {
		t.Fatalf("RecordChange(trade): %v", err)
	}
	if _, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeCashDividend, HoldingID: trade.Activity.TradeDetail.HoldingID, Amount: "15", Currency: "USD",
	}); err != nil {
		t.Fatalf("RecordChange(cash_dividend): %v", err)
	}
	page, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{InstrumentID: &fx.instrumentID, Limit: 10})
	if err != nil {
		t.Fatalf("ListActivityPage: %v", err)
	}
	if len(page.Activities) != 2 || !((page.Activities[0].Kind == "cash_dividend" && page.Activities[1].Kind == "buy") || (page.Activities[0].Kind == "buy" && page.Activities[1].Kind == "cash_dividend")) {
		t.Fatalf("instrument-filtered page = %+v, want dividend and buy activities", page.Activities)
	}
	oldest := page.Activities[1]
	anchored, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{
		InstrumentID: &fx.instrumentID, AnchorID: oldest.ID, Limit: 1,
	})
	if err != nil || len(anchored.Activities) != 1 || anchored.Activities[0].ID != oldest.ID || anchored.HasMore {
		t.Fatalf("instrument anchor page = %+v, err %v", anchored, err)
	}
	newer, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{
		InstrumentID: &fx.instrumentID, AfterID: oldest.ID, AfterEffectiveAt: oldest.EffectiveAt, AfterCreatedAt: oldest.CreatedAt,
		Newer: true, Limit: 1,
	})
	if err != nil || len(newer.Activities) != 1 || newer.Activities[0].ID != page.Activities[0].ID || newer.HasMore {
		t.Fatalf("newer instrument page = %+v, err %v", newer, err)
	}
}

func TestDailySnapshotStateAndRebuild(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	bootstrap, err := household.NewService(fx.app).Bootstrap(ctx)
	if err != nil {
		t.Fatalf("Bootstrap: %v", err)
	}
	state, err := fx.service.DailySnapshotState(ctx, bootstrap.Household.ID)
	if err != nil {
		t.Fatalf("DailySnapshotState: %v", err)
	}
	if state.HouseholdID != bootstrap.Household.ID {
		t.Fatalf("HouseholdID = %q, want %q", state.HouseholdID, bootstrap.Household.ID)
	}
	// The remaining rebuild endpoint must still reject the current, open day.
	today := time.Now().UTC().Format("2006-01-02")
	_, err = fx.service.RebuildHistoricalSnapshots(ctx, today, today)
	if err == nil {
		t.Fatal("want an error for a not-yet-closed local day")
	}
	wireErr, ok := apierror.Parse(err.Error())
	if !ok || wireErr.Code != "invalid_change_time" {
		t.Fatalf("err = %v, want invalid_change_time", err)
	}
}

func TestRecordChangeMutationIDIsIdempotent(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	mutationID := "11111111-1111-4111-8111-111111111111"
	request := history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "25", Currency: "USD", Reason: "contribution", MutationID: mutationID,
	}
	first, err := fx.service.RecordChange(ctx, request)
	if err != nil {
		t.Fatalf("first RecordChange: %v", err)
	}
	replay, err := fx.service.RecordChange(ctx, request)
	if err != nil {
		t.Fatalf("replay RecordChange: %v", err)
	}
	if replay.Activity.ID != first.Activity.ID {
		t.Fatalf("replay activity ID = %s, want %s", replay.Activity.ID, first.Activity.ID)
	}
	conflict := request
	conflict.Amount = "50"
	_, err = fx.service.RecordChange(ctx, conflict)
	if err == nil {
		t.Fatal("expected conflict for same mutation ID and different payload")
	}
	wireErr, ok := apierror.Parse(err.Error())
	if !ok || wireErr.Code != "conflict" || wireErr.Field != "mutationId" {
		t.Fatalf("err = %v, want conflict mutationId", err)
	}
}

func TestValueCorrectionDTOIntegration(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	first, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{Kind: history.ChangeValueUpdate, AccountID: fx.checkingID, NewValue: "1100", NewValueCurrency: "USD", Reason: "other"})
	if err != nil {
		t.Fatal(err)
	}
	second, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{Kind: history.ChangeValueUpdate, AccountID: fx.checkingID, NewValue: "1200", NewValueCurrency: "USD", Reason: "other"})
	if err != nil {
		t.Fatal(err)
	}
	_, err = fx.service.FixChange(ctx, first.Activity.ID, history.ChangeCommandRequest{Kind: history.ChangeValueUpdate, AccountID: fx.checkingID, NewValue: "1200", NewValueCurrency: "USD", Reason: "other"})
	if err != nil {
		t.Fatal(err)
	}
	dto, err := fx.service.Activity(ctx, second.Activity.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(dto.Resulting) != 1 || dto.Resulting[0].Amount != "1200" {
		t.Fatalf("DTO: %+v", dto)
	}
}

func TestListActivityPageComputesExactAccountChange(t *testing.T) {
	fx := newFixture(t)
	ctx := context.Background()
	if _, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "1000", Currency: "USD", Reason: "income",
	}); err != nil {
		t.Fatal(err)
	}
	_, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeCashTransfer, FromAccountID: fx.checkingID, ToAccountID: fx.savingsID,
		Sent: "50.25", SentCurrency: "USD", Received: "50.25", ReceivedCurrency: "USD",
		Fee: "2.50", FeeCurrency: "USD",
	})
	if err != nil {
		t.Fatal(err)
	}
	accountID := fx.checkingID
	page, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{AccountID: &accountID, Limit: 10})
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Activities) == 0 || page.Activities[0].AccountChange == nil {
		t.Fatalf("expected Go-computed AccountChange, got %+v", page.Activities)
	}
	got := page.Activities[0].AccountChange
	if got.Amount != "-52.75" || got.Currency != "USD" {
		t.Fatalf("AccountChange = %+v, want -52.75 USD", got)
	}

	if err := account.NewService(fx.app).ArchiveAccount(ctx, fx.savingsID, true); err != nil {
		t.Fatal(err)
	}
	archived, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{AccountID: &fx.savingsID, Limit: 10})
	if err != nil {
		t.Fatal(err)
	}
	if len(archived.Activities) == 0 || archived.Activities[0].ID != page.Activities[0].ID {
		t.Fatalf("expected the same transfer in archived savings: %+v", archived.Activities)
	}
	if change := archived.Activities[0].AccountChange; change == nil || change.Amount != "50.25" || change.Currency != "USD" {
		t.Fatalf("archived savings change = %+v, want +50.25 USD", change)
	}
	all, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{Limit: 10})
	if err != nil {
		t.Fatal(err)
	}
	for _, activity := range all.Activities {
		if activity.AccountChange != nil {
			t.Fatalf("unscoped activity has account change: %+v", activity)
		}
	}
}
