package mcpserver

import (
	"encoding/json"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

func TestWealthReportAnnualDebtPages(t *testing.T) {
	ctx := t.Context()
	s, app, _, bank := wealthReportMCPFixture(t)
	boot, err := app.Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 8, 10, 12, 0, 0, 0, time.UTC)
	testfixture.SetClock(app, func() time.Time { return now })
	var loans []domain.AccountID
	for _, name := range []string{"A loan", "B loan"} {
		loan, err := app.CreateAccount(ctx, application.AccountInput{
			Name: name, AccountType: "loan", BalanceSheetRole: "liability", TrackingMode: "balance", DefaultCurrency: "CNY",
			IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID}, InitialAmount: "500",
		})
		if err != nil {
			t.Fatal(err)
		}
		loans = append(loans, loan.Account.ID)
	}
	principal, _ := domain.ParseMoney("2", "CNY")
	fee, _ := domain.ParseMoney("0.25", "CNY")
	// One account exceeds the budget on its own. The second exercises the
	// account cursor and the event-to-account link at the boundary.
	for n := range 183 {
		now = now.Add(16 * time.Hour)
		loan := loans[0]
		if n == 182 {
			loan = loans[1]
		}
		payment, err := app.RecordChange(ctx, domain.DebtPaymentInput{
			HouseholdID: boot.Household.ID, DebtAccountID: loan, CashAccountID: bank,
			Principal: principal, InterestOrFee: &fee, EffectiveAt: now,
		})
		if err != nil {
			t.Fatal(err)
		}
		if n == 0 {
			now = now.Add(time.Minute)
			if _, err := app.UndoChange(ctx, payment.Activity.ID); err != nil {
				t.Fatal(err)
			}
		}
	}
	now = time.Date(2027, 1, 2, 12, 0, 0, 0, time.UTC)
	const id = "year/2026-01-01/2026-12-31/"
	report, err := app.GenerateWealthReport(ctx, id, false)
	if err != nil {
		t.Fatal(err)
	}
	s.reads.activate(1)
	for _, book := range report.Debt {
		if rows, err := readRows(book.Accounts); err != nil || len(rows) != 2 || len(rows[0]) <= contextWireLimit {
			t.Fatalf("expected one oversized account in the archived report: %v", err)
		}
		in := WealthReportReadInput{ID: id, Sections: []string{"debt"}, Limit: 1}
		if !book.Household {
			in.Currency = book.Currency
		}
		first, err := s.pagedWealthReportDetail(ctx, 1, in)
		if err != nil {
			t.Fatal(err)
		}
		if ok, err := readFits(first); err != nil || !ok || first.Delivery == nil || first.Delivery.SelectionComplete {
			t.Fatalf("invalid first page: %+v %v", first.Delivery, err)
		}
		var summary wealthReportReadSummary
		raw, err := jsoncodec.Marshal(first.Summary)
		if err != nil || jsoncodec.Unmarshal(raw, &summary) != nil || summary.DebtPages == nil {
			t.Fatal("missing debt page references", err)
		}
		ref := summary.DebtPages
		if ref.AccountsSection != "debtAccounts" || ref.AccountCount != 2 || ref.EventsSection != "debtEvents" || ref.EventCount != 368 {
			t.Fatalf("unexpected debt page references: %+v", ref)
		}
		read := func(section string) []json.RawMessage {
			t.Helper()
			page := first.Sections[section]
			rows := page.Items
			for page.Page.HasMore {
				next, err := s.reads.page(1, ReadPageInput{first.CaptureID, section, *page.Page.NextCursor, 1})
				if err != nil {
					t.Fatalf("paging %s: %v", section, err)
				}
				if ok, err := readFits(next); err != nil || !ok || len(next.Items) != 1 {
					t.Fatalf("invalid %s continuation: %+v %v", section, next.Page, err)
				}
				rows = append(rows, next.Items...)
				page = ReadSection{next.Items, *next.Page}
			}
			if len(rows) != page.Page.Total {
				t.Fatalf("%s returned %d of %d", section, len(rows), page.Page.Total)
			}
			return rows
		}
		head := read("debt")
		var totals application.WealthReportDebt
		if len(head) != 1 || jsoncodec.Unmarshal(head[0], &totals) != nil || totals.Accounts != nil ||
			totals.Household != book.Household || totals.Currency != book.Currency || !reflect.DeepEqual(totals.WealthReportDebtFlows, book.WealthReportDebtFlows) {
			t.Fatal("debt totals differed from the archive")
		}
		accounts, events := read(ref.AccountsSection), read(ref.EventsSection)
		if len(accounts) != ref.AccountCount || len(events) != ref.EventCount {
			t.Fatalf("got %d accounts, %d events", len(accounts), len(events))
		}
		index := 0
		for n, account := range book.Accounts {
			var got struct {
				application.WealthReportDebtAccount
				EventCount int `json:"eventCount"`
			}
			want := account
			want.Events = nil
			if err := jsoncodec.Unmarshal(accounts[n], &got); err != nil || got.EventCount != len(account.Events) || !reflect.DeepEqual(got.WealthReportDebtAccount, want) {
				t.Fatalf("account %d differs from archive: %+v %v", n, got, err)
			}
			for j, event := range account.Events {
				var row struct {
					AccountID string `json:"accountId"`
					EventID   string `json:"eventId"`
					application.WealthReportDebtEvent
				}
				if err := jsoncodec.Unmarshal(events[index], &row); err != nil || row.AccountID != account.AccountID ||
					row.EventID != account.AccountID+"/"+strconv.Itoa(j+1) || !reflect.DeepEqual(row.WealthReportDebtEvent, event) {
					t.Fatalf("incorrect or duplicate event %d: %+v %v", index, row, err)
				}
				index++
			}
		}
	}
	if len(report.Debt) != 2 {
		t.Fatalf("expected household and native scopes, got %d", len(report.Debt))
	}
}

func TestWealthReportDebtSmallAndOversizedRows(t *testing.T) {
	in := WealthReportReadInput{Sections: []string{"debt"}, Limit: 1}
	var report application.WealthReportDetail
	report.Debt = []application.WealthReportDebt{{Household: true, Currency: "USD", Accounts: []application.WealthReportDebtAccount{{
		AccountID: "loan", Events: []application.WealthReportDebtEvent{{ActivityID: "a", Kind: "payment"}},
	}}}}
	want, _ := readRows(report.Debt)
	capture, err := wealthReportDetailCapture(in, report, "")
	if err != nil || len(capture.Sections) != 1 || capture.Summary.(wealthReportReadSummary).DebtPages != nil || !reflect.DeepEqual(capture.Sections["debt"], want) {
		t.Fatal("small debt rows must preserve their original nested shape", err)
	}
	report.Debt[0].Accounts[0].AccountName = strings.Repeat("x", contextWireLimit)
	if _, err := wealthReportDetailCapture(in, report, ""); err == nil || !strings.Contains(err.Error(), "too_large") {
		t.Fatalf("oversized individual account should fail during capture: %v", err)
	}
	report.Debt[0].Accounts[0].AccountName = "A loan"
	report.Debt[0].Accounts[0].Events[0].ActivityID = strings.Repeat("x", contextWireLimit)
	if _, err := wealthReportDetailCapture(in, report, ""); err == nil || !strings.Contains(err.Error(), "debtEvents") {
		t.Fatalf("oversized event should identify its section during capture: %v", err)
	}
}
