package sqlite

import (
	"slices"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestAnalysisOpeningCoverageKeepsBothInferenceEdges(t *testing.T) {
	db, _, household, _, instrument := seedPortfolioRepository(t)
	ctx := t.Context()
	const at = "2026-08-24T12:00:00Z"
	if _, err := db.SQL.ExecContext(ctx, `UPDATE instruments SET provider_key='synthetic', provider_symbol='QQQ', market_code='US' WHERE id=?`, instrument.ID.String()); err != nil {
		t.Fatal(err)
	}
	for _, date := range []string{"2026-08-13", "2026-08-17", "2026-08-19", "2026-08-25", "2026-08-27"} {
		id := domain.NewInstrumentQuoteID().String()
		if _, err := db.SQL.ExecContext(ctx, `INSERT INTO instrument_quotes(id,instrument_id,unit_price,currency,source_kind,source_key,quoted_at,created_at,
 observation_kind,effective_date,fetched_at,source_policy_version) VALUES(?,?,'11','USD','provider','synthetic',?,?,'close',?,?,'test-policy')`,
			id, instrument.ID.String(), at, at, date, at); err != nil {
			t.Fatal(err)
		}
		if _, err := db.SQL.ExecContext(ctx, `INSERT INTO instrument_observation_slots VALUES(?,'synthetic',0,'test-policy',?,'close',?,?)`,
			instrument.ID.String(), date, id, at); err != nil {
			t.Fatal(err)
		}
	}
	for _, target := range []string{"USD/CNY", "EUR/CNY"} {
		for _, date := range []string{"2026-08-17", "2026-08-22", "2026-08-25"} {
			if _, err := db.SQL.ExecContext(ctx, `INSERT INTO market_data_day_status(target_type,target_id,provider_key,household_id,binding_revision,
 source_policy_version,effective_date,status,reason,checked_at) VALUES('fx',?,'synthetic',?,0,'test-policy',?,'no_observation','closed',?)`, target, household.ID.String(), date, at); err != nil {
				t.Fatal(err)
			}
		}
	}
	scope := openingMarketScope{instrumentIDs: `["` + instrument.ID.String() + `"]`, fxTargets: `["USD/CNY","CNY/USD"]`,
		hasInstruments: true, hasFX: true, marketDate: "2026-08-24", priceSince: "2026-08-19", fxSince: "2026-08-19"}
	coverage, err := listInstrumentHistoryCoverageForRouteSet(ctx, db.SQL, household.ID, true, &scope)
	if err != nil || len(coverage) != 1 {
		t.Fatalf("opening instrument coverage: %v %v", coverage, err)
	}
	if got := coverage[0].CloseMarketDates; !slices.Equal(got, []string{"2026-08-17", "2026-08-19", "2026-08-25"}) {
		t.Fatalf("closing observations do not bracket the requested dates: %v", got)
	}
	if !domain.InferredInstrumentClosure(coverage[0], "2026-08-20") {
		t.Fatal("coverage trim removed inferred closure evidence")
	}
	fx, err := listFXHistoryCoverageScoped(ctx, db.SQL, household.ID, &scope)
	if err != nil || len(fx) != 1 || fx[0].BaseCurrency != "USD" || !slices.Equal(fx[0].NoObservationDates, []string{"2026-08-22"}) {
		t.Fatalf("opening FX coverage: %v %v", fx, err)
	}
}
