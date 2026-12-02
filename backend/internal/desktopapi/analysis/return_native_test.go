package analysis

import (
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
)

func TestNativeReturnCalendarWireTellsZeroFromMissingRate(t *testing.T) {
	t.Parallel()
	zero, err := domain.ParseSignedMoney("0", "USD")
	if err != nil {
		t.Fatal(err)
	}
	dto := NativeReturnCalendarDTO{
		ReturnCalendarDTO: ReturnCalendarDTO{Currency: "USD"},
		Summary: NativeReturnCalendarSummaryDTO{
			ReturnCalendarSummaryDTO: wire.ReturnCalendarSummaryDTO{ReturnAmount: wire.FromSignedMoneyPtr(&zero), TotalDays: 1},
			RateMissingReason:        "unrated_amount",
		},
		Cells: []NativeReturnDayDTO{fromNativeReturnDay(application.ReturnDayResult{
			Date: "2026-08-01", Currency: "USD", ReturnAmount: &zero,
			AmountStatus: application.ReturnAmountComplete, RateMissingReason: "nonpositive_capital",
		})},
	}
	payload, err := jsoncodec.Marshal(dto)
	if err != nil {
		t.Fatal(err)
	}
	var decoded NativeReturnCalendarDTO
	if err := jsoncodec.Unmarshal(payload, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded.Currency != "USD" || decoded.Summary.TotalDays != 1 || decoded.Summary.ReturnAmount == nil ||
		decoded.Summary.ReturnAmount.Amount != "0" || decoded.Summary.ReturnRate != nil || decoded.Summary.RateMissingReason != "unrated_amount" || len(decoded.Cells) != 1 {
		t.Fatalf("native calendar shape = %s", payload)
	}
	cell := decoded.Cells[0]
	if cell.Date != "2026-08-01" || cell.ReturnAmount == nil || cell.ReturnAmount.Amount != "0" ||
		cell.ReturnRate != nil || cell.RateMissingReason != "nonpositive_capital" || cell.ValuationMissing {
		t.Fatalf("native calendar cell = %s", payload)
	}
	for _, tc := range []struct {
		rated    int
		coverage wire.ReturnDayCoverageDTO
		expected string
	}{
		{rated: 1, coverage: wire.ReturnDayCoverageDTO{MissingValuationDays: 2}, expected: "insufficient_rate_coverage"},
		{coverage: wire.ReturnDayCoverageDTO{MissingValuationDays: 2}, expected: "valuation_missing"},
		{coverage: wire.ReturnDayCoverageDTO{AmountWithoutRateDays: 2}, expected: "unrated_amount"},
		{expected: "no_return_data"},
	} {
		if got := periodRateMissingReason(nil, tc.rated, tc.coverage); got != tc.expected {
			t.Errorf("rated %d coverage %+v gave %s, want %s", tc.rated, tc.coverage, got, tc.expected)
		}
	}
}
