package investment_test

import (
	"context"
	"errors"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/instrument"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/investment"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/quote"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
)

func TestNativeInvestmentReadPreservesValuesQuoteDatesAndMissingCoverage(t *testing.T) {
	ctx := t.Context()
	data := nativeFixture(t)
	priced := data.makeInstrument(t, "Known Fund")
	unknown := data.makeInstrument(t, "Unquoted Fund")
	position := data.post(t, history.ChangeCommandRequest{Kind: history.ChangePositionImport,
		InstrumentID: priced.ID, AccountID: data.accounts[0], Quantity: "2", UnitCost: "1.2345", Currency: "USD"})
	missing := data.post(t, history.ChangeCommandRequest{Kind: history.ChangePositionImport,
		InstrumentID: unknown.ID, AccountID: data.accounts[1], Quantity: "1", UnitCost: "2", Currency: "USD"})
	observation, err := data.quotes.AppendManualInstrumentQuote(ctx, priced.ID, "3.4567", "2026-06-01T15:00:00Z", false)
	if err != nil {
		t.Fatal(err)
	}
	result, err := data.investments.List(ctx, investment.ListRequest{})
	if err != nil || len(result.Holdings) != 2 || result.Summary.Currency != "USD" || result.Summary.PositionCount != 2 ||
		result.Summary.Valuation.Total != nil || result.Summary.Valuation.KnownSubtotal == nil || result.Summary.Valuation.KnownSubtotal.Amount != "6.9134" ||
		result.Summary.Valuation.Quality.UnpricedCount != 1 || len(result.Summary.MissingInputs) != 1 {
		t.Fatalf("unexpected priced subtotal and missing valuation: %+v, %v", result, err)
	}
	known, gap := nativeRow(t, result.Holdings, priced.ID), nativeRow(t, result.Holdings, unknown.ID)
	if known.Amounts.TotalCost == nil || known.Amounts.TotalCost.Amount != "2.469" || known.Amounts.CurrentValue == nil || known.Amounts.CurrentValue.Amount != "6.9134" ||
		known.Amounts.UnrealizedGain == nil || known.Amounts.UnrealizedGain.Amount != "4.4444" || known.BaseValue == nil || known.BaseValue.Amount != "6.9134" ||
		known.PriceEvidence == nil || known.PriceEvidence.QuotedAt != observation.QuotedAt || known.WeightBPS != nil || len(known.Holdings) != 1 ||
		known.Holdings[0].AccountID != data.accounts[0] || known.Holdings[0].HoldingID != *position.Effects[0].HoldingID {
		t.Fatalf("native cost, value, evidence and position identity differ: %+v", known)
	}
	if gap.Amounts.TotalCost == nil || gap.Amounts.TotalCost.Amount != "2" || gap.Amounts.CurrentValue != nil || gap.Amounts.UnrealizedGain != nil ||
		gap.BaseValue != nil || gap.PriceEvidence != nil || gap.WeightBPS != nil || gap.Amounts.ValueMissingReason == "" {
		t.Fatalf("unquoted position did not preserve cost or absence of market value: %+v", gap)
	}
	filtered, err := data.investments.List(ctx, investment.ListRequest{AccountID: &data.accounts[0]})
	if err != nil || len(filtered.Holdings) != 1 || filtered.Holdings[0].InstrumentID != priced.ID || filtered.Holdings[0].WeightBPS == nil ||
		*filtered.Holdings[0].WeightBPS != 10000 || filtered.Summary.Valuation.Total == nil || filtered.Summary.Valuation.Total.Amount != "6.9134" {
		t.Fatalf("account identity scope did not isolate the correct positions and weight: %+v, %v", filtered, err)
	}
	detail, err := data.investments.Detail(ctx, investment.DetailRequest{InstrumentID: priced.ID, Range: "30d"})
	if err != nil || detail.Instrument.ID != priced.ID || detail.Position == nil || detail.LatestQuote == nil || detail.LatestQuote.QuotedAt != observation.QuotedAt ||
		len(detail.QuoteSeries.Points) != 1 || detail.QuoteSeries.Points[0].Value != "3.4567" || detail.QuoteSeries.Points[0].QuotedAt != observation.QuotedAt {
		t.Fatalf("instrument detail lost the stored quote series or position: %+v, %v", detail, err)
	}
	metadata, err := data.investments.Detail(ctx, investment.DetailRequest{InstrumentID: priced.ID, Section: "instrument"})
	if err != nil || metadata.Instrument.ID != priced.ID || metadata.Position != nil || metadata.LatestQuote != nil || len(metadata.QuoteSeries.Points) != 0 {
		t.Fatalf("metadata request included holdings or quotes: %+v, %v", metadata, err)
	}
	positionOnly, err := data.investments.Detail(ctx, investment.DetailRequest{InstrumentID: priced.ID, Section: "position"})
	if err != nil || positionOnly.Position == nil || positionOnly.Position.Amounts.TotalCost.Amount != "2.469" || positionOnly.LatestQuote != nil || len(positionOnly.QuoteSeries.Points) != 0 {
		t.Fatalf("position request did not preserve the cost or included hidden prices: %+v, %v", positionOnly, err)
	}
	prices, err := data.investments.Detail(ctx, investment.DetailRequest{InstrumentID: priced.ID, Section: "prices", Range: "30d"})
	if err != nil || prices.Position != nil || prices.LatestQuote == nil || prices.LatestQuote.QuotedAt != observation.QuotedAt ||
		!slices.Equal(prices.QuoteSeries.Points, detail.QuoteSeries.Points) || len(prices.QuoteSeries.Observations) != 0 || len(detail.QuoteSeries.Observations) == 0 {
		t.Fatalf("price request lost plotted prices or included hidden data: %+v, %v", prices, err)
	}
	data.post(t, history.ChangeCommandRequest{Kind: history.ChangePositionAdjustment, HoldingID: *missing.Effects[0].HoldingID, Quantity: "1"})
	current, err := data.investments.List(ctx, investment.ListRequest{})
	if err != nil || len(current.Holdings) != 1 || current.Holdings[0].InstrumentID != priced.ID {
		t.Fatalf("current investment list included a closed position: %+v, %v", current, err)
	}
	all, err := data.investments.List(ctx, investment.ListRequest{IncludeClosed: true})
	if err != nil || len(all.Holdings) != 2 || nativeRow(t, all.Holdings, unknown.ID).Amounts.Quantity != "0" {
		t.Fatalf("closed-position scope did not preserve the original instrument: %+v, %v", all, err)
	}
}

func TestNativeInvestmentTransactionsKeepCashAndHoldingsInSync(t *testing.T) {
	ctx := t.Context()
	data := nativeFixture(t)
	item := data.makeInstrument(t, "Investment")
	cash := data.post(t, history.ChangeCommandRequest{Kind: history.ChangeMoneyAdded, AccountID: data.accounts[0], Amount: "100", Currency: "USD"})
	plan := data.preview(t, history.ChangeCommandRequest{Kind: history.ChangeTrade, Side: "buy", InstrumentID: item.ID,
		SettlementAccountID: data.accounts[0], Quantity: "2", Gross: "15.4567", GrossCurrency: "USD", Fee: "0.1234", FeeCurrency: "USD"})
	postList, err := data.ledger.ListActivityPage(ctx, history.ActivityQueryRequest{})
	if err != nil || len(postList.Activities) != 1 || postList.Activities[0].ID != cash.Activity.ID ||
		!slices.ContainsFunc(plan.Preview.Review, func(row wire.EndpointChangeDTO) bool { return row.Target == "account_cash" && row.After == "84.4199" }) ||
		!slices.ContainsFunc(plan.Preview.Review, func(row wire.EndpointChangeDTO) bool { return row.Target == "holding_quantity" && row.After == "2" }) {
		t.Fatalf("buy preview failed to show both changes without writing: %+v, %+v, %v", plan, postList, err)
	}
	buy := data.confirm(t, plan.PlanID)
	if buy.Activity.TradeDetail == nil || buy.Activity.TradeDetail.InstrumentID != item.ID || data.confirm(t, plan.PlanID).Activity.ID != buy.Activity.ID {
		t.Fatalf("trade receipt lost the instrument link or was posted twice: %+v", buy)
	}
	fromHolding := buy.Activity.TradeDetail.HoldingID
	dividend := data.post(t, history.ChangeCommandRequest{Kind: history.ChangeCashDividend, HoldingID: fromHolding, Amount: "2.3456", Currency: "EUR"})
	if dividend.Activity.DividendDetail == nil || dividend.Activity.DividendDetail.HoldingID != fromHolding || dividend.Resulting[0].Currency != "EUR" ||
		dividend.Resulting[0].Amount != "2.3456" {
		t.Fatalf("foreign dividend did not use a separate cash sleeve: %+v", dividend)
	}
	move := data.post(t, history.ChangeCommandRequest{Kind: history.ChangePositionTransfer, FromHoldingID: fromHolding,
		ToAccountID: data.accounts[1], Quantity: "0.75"})
	if len(move.Effects) != 2 || move.Effects[1].HoldingID == nil || *move.Effects[1].HoldingID == fromHolding {
		t.Fatalf("transfer did not atomically resolve the destination account and holding: %+v", move)
	}
	sell := data.post(t, history.ChangeCommandRequest{Kind: history.ChangeTrade, Side: "sell", InstrumentID: item.ID, HoldingID: fromHolding,
		SettlementAccountID: data.accounts[0], Quantity: "1.25", Gross: "11.9876", GrossCurrency: "USD", Fee: "0.0123", FeeCurrency: "USD"})
	if !slices.ContainsFunc(sell.Resulting, func(row wire.EndpointViewDTO) bool { return row.Target == "account_cash" && row.Amount == "96.3952" }) {
		t.Fatalf("sale did not receive net cash after fees: %+v", sell)
	}
	portfolio, err := data.investments.List(ctx, investment.ListRequest{})
	if err != nil || len(portfolio.Holdings) != 1 || len(portfolio.Holdings[0].Holdings) != 1 ||
		portfolio.Holdings[0].Holdings[0].AccountID != data.accounts[1] || portfolio.Holdings[0].Amounts.Quantity != "0.75" ||
		portfolio.Holdings[0].Amounts.TotalCost == nil || portfolio.Holdings[0].Amounts.TotalCost.Amount != "5.8425" {
		t.Fatalf("post-trade book lost transferred cost or quantity: %+v, %v", portfolio, err)
	}
	activities, err := data.ledger.ListActivityPage(ctx, history.ActivityQueryRequest{InstrumentID: &item.ID})
	if err != nil || len(activities.Activities) != 4 {
		t.Fatalf("related ledger records cannot be found by instrument ID: %+v, %v", activities, err)
	}
	for _, accountID := range data.accounts {
		accountActivities, err := data.ledger.ListActivityPage(ctx, history.ActivityQueryRequest{
			AccountID: &accountID, InstrumentID: &item.ID, Kinds: []string{"position_transfer"},
		})
		if err != nil || len(accountActivities.Activities) != 1 || accountActivities.Activities[0].ID != move.Activity.ID {
			t.Fatalf("account+instrument filter lost a holding-only transfer: %+v, %v", accountActivities, err)
		}
	}
	opts, err := data.ledger.LedgerOptions(ctx)
	if err != nil || len(opts.Holdings) != 2 || !slices.Contains(opts.InstrumentTypes, "stock") {
		t.Fatalf("position form metadata is missing: %+v, %v", opts, err)
	}
	if len(opts.Instruments) != 1 || opts.Instruments[0].ID != item.ID || opts.Instruments[0].QuoteCurrency != "USD" || opts.Instruments[0].Type != "stock" {
		t.Fatalf("instrument picker lost native currency or ID: %+v", opts.Instruments)
	}
}

type nativeInvestmentFixture struct {
	investments *investment.Service
	ledger      *history.Service
	quotes      *quote.Service
	accounts    [2]string
	ctx         context.Context
	stamp       string
}

func nativeFixture(t *testing.T) nativeInvestmentFixture {
	t.Helper()
	ctx := t.Context()
	app := apitest.NewService(t)
	stamp := time.Date(2026, 6, 1, 15, 30, 0, 0, time.UTC)
	app.SetClock(func() time.Time { return stamp })
	householdService := household.NewService(app)
	if err := householdService.CompleteOnboarding(ctx, household.CompleteOnboardingRequest{
		HouseholdName: "Native investment family", BaseCurrency: "USD", MemberNames: []string{"QA"},
		Timezone: "Asia/Singapore", HistoryStartDate: "2026-05-01",
	}); err != nil {
		t.Fatal(err)
	}
	boot, err := householdService.Bootstrap(ctx)
	if err != nil || len(boot.Members) != 1 {
		t.Fatalf("synthetic member setup: %+v, %v", boot, err)
	}
	data := nativeInvestmentFixture{investments: investment.NewService(app), ledger: history.NewService(app), quotes: quote.NewService(app),
		ctx: ctx, stamp: wire.FormatTime(stamp)}
	for i, name := range []string{"Custody A", "Custody B"} {
		record, err := account.NewService(app).CreateAccount(ctx, account.CreateAccountRequest{
			Name: name, AccountType: "brokerage", BalanceSheetRole: "asset", TrackingMode: "holdings", DefaultCurrency: "USD",
			OwnerIDs: []string{boot.Members[0].ID}, IncludeInPortfolio: true,
		})
		if err != nil {
			t.Fatal(err)
		}
		data.accounts[i] = record.Account.ID
	}
	return data
}

func (f nativeInvestmentFixture) makeInstrument(t *testing.T, name string) wire.InstrumentDTO {
	t.Helper()
	item, err := f.investments.CreateInstrument(f.ctx, instrument.InstrumentRequest{Name: name, Type: "stock", QuoteCurrency: "USD"})
	if err != nil || item.ID == "" || item.QuoteSource != "manual" {
		t.Fatalf("create synthetic investment: %+v, %v", item, err)
	}
	_, err = f.investments.CreateInstrument(f.ctx, instrument.InstrumentRequest{Name: "Provider", Type: "stock", QuoteCurrency: "USD", QuoteSource: "provider"})
	var problem *apierror.WireError
	if !errors.As(err, &problem) || problem.Field != "quoteSource" {
		t.Fatalf("stage-3 create accepted a provider setup: %v", err)
	}
	return item
}

func (f nativeInvestmentFixture) preview(t *testing.T, command history.ChangeCommandRequest) history.LedgerPreviewDTO {
	t.Helper()
	command.EffectiveAt = f.stamp
	preview, err := f.ledger.PreviewLedgerChange(f.ctx, history.LedgerPreviewRequest{Operation: "record", Command: &command})
	if err != nil || preview.PlanID == "" {
		t.Fatalf("preview %s: %+v, %v", command.Kind, preview, err)
	}
	return preview
}

func (f nativeInvestmentFixture) confirm(t *testing.T, plan string) wire.ChangePreviewDTO {
	t.Helper()
	result, err := f.ledger.ConfirmLedgerChange(f.ctx, plan)
	if err != nil || result.Activity.ID == "" {
		t.Fatalf("confirm: %+v, %v", result, err)
	}
	return result
}

func (f nativeInvestmentFixture) post(t *testing.T, command history.ChangeCommandRequest) wire.ChangePreviewDTO {
	t.Helper()
	return f.confirm(t, f.preview(t, command).PlanID)
}

func nativeRow(t *testing.T, rows []investment.RowDTO, id string) investment.RowDTO {
	t.Helper()
	index := slices.IndexFunc(rows, func(row investment.RowDTO) bool { return row.InstrumentID == id })
	if index < 0 {
		t.Fatalf("missing instrument %s in %+v", id, rows)
	}
	return rows[index]
}
