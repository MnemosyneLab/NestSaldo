package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

// Schema 2 preference observations identify the source kind, but not which
// provider was selected. Link an explicit choice to its immutable definition
// without changing the binding revision shared by quotes and coverage.
const providerSelectionPrefix = "instrument.provider-selection.v1."

type providerSelection struct {
	ProviderKey     string `json:"providerKey"`
	BindingRevision int    `json:"bindingRevision"`
	Order           int64  `json:"order"`
}

func appendInstrumentSelectionTx(ctx context.Context, tx *sql.Tx, observation domain.InstrumentPreferenceObservation) error {
	if err := appendInstrumentPreferenceObservationTx(ctx, tx, observation); err != nil || observation.SourceKind != domain.QuoteSourceProvider {
		return err
	}
	// The preference insert already advanced the household's source revision
	// in this transaction. It orders edits even at identical ledger timestamps.
	var choice providerSelection
	err := tx.QueryRowContext(ctx, `
		SELECT b.provider_key, b.binding_revision, r.revision
		FROM instruments i JOIN instrument_provider_bindings b
		  ON b.instrument_id=i.id AND b.provider_key=i.provider_key AND b.provider_symbol=i.provider_symbol
		JOIN instrument_provider_binding_revisions d
		  ON d.instrument_id=b.instrument_id AND d.provider_key=b.provider_key AND d.binding_revision=b.binding_revision
		  AND d.provider_symbol=b.provider_symbol AND d.enabled=1
		JOIN financial_source_revision r ON r.household_id=i.household_id
		WHERE i.id=? AND b.enabled=1`, observation.InstrumentID.String()).Scan(&choice.ProviderKey, &choice.BindingRevision, &choice.Order)
	if errors.Is(err, sql.ErrNoRows) {
		return &domain.Error{Code: domain.ErrValidation, Field: "provider", Message: "an enabled provider binding is required"}
	}
	if err != nil {
		return err
	}
	raw, err := jsoncodec.Marshal(choice)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO app_configuration(key,value) VALUES(?,?)`, providerSelectionPrefix+observation.ID.String(), string(raw))
	return err
}

func syncInstrumentBindingFromInstrumentTx(ctx context.Context, tx *sql.Tx, instrument domain.Instrument) error {
	if instrument.ProviderKey == nil || instrument.ProviderSymbol == nil {
		return nil
	}
	market := ""
	if instrument.MarketCode != nil {
		market = *instrument.MarketCode
	}
	_, changed, err := syncInstrumentProviderBindingTx(ctx, tx, instrument.ID.String(), *instrument.ProviderKey, *instrument.ProviderSymbol, market, instrument.QuoteCurrency.String(), instrument.UpdatedAt)
	if err != nil || !changed {
		return err
	}
	return markInstrumentBindingHistoryDirtyTx(ctx, tx, instrument.ID, instrument.UpdatedAt)
}

func latestInstrumentObservationKind(source domain.QuoteSourceKind) string {
	if source == domain.QuoteSourceManual {
		return "manual"
	}
	return "realtime"
}

func latestFXObservationKind(source domain.QuoteSourceKind) string {
	if source == domain.QuoteSourceManual {
		return "manual"
	}
	return "latest"
}

func syncInstrumentProviderBindingTx(ctx context.Context, tx *sql.Tx, instrumentID, providerKey, providerSymbol, market, currency string, at time.Time) (int, bool, error) {
	providerKey = strings.TrimSpace(providerKey)
	providerSymbol = strings.TrimSpace(providerSymbol)
	if providerKey == "" || providerSymbol == "" {
		return 0, false, nil
	}
	var revision int
	var currentSymbol string
	err := tx.QueryRowContext(ctx, `SELECT binding_revision, provider_symbol FROM instrument_provider_bindings WHERE instrument_id = ? AND provider_key = ?`, instrumentID, providerKey).Scan(&revision, &currentSymbol)
	if errors.Is(err, sql.ErrNoRows) {
		if _, err := tx.ExecContext(ctx, `INSERT INTO instrument_provider_bindings(instrument_id, provider_key, provider_symbol, market, currency, enabled, created_at, updated_at, binding_revision, effective_from) VALUES(?, ?, ?, ?, ?, 1, ?, ?, 1, ?)`, instrumentID, providerKey, providerSymbol, nullableEmpty(market), nullableEmpty(currency), formatTimestamp(at), formatTimestamp(at), formatTimestamp(at)); err != nil {
			return 0, false, err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO instrument_provider_binding_revisions(instrument_id, provider_key, binding_revision, provider_symbol, market, currency, enabled, effective_from, created_at) VALUES(?, ?, 1, ?, ?, ?, 1, ?, ?)`, instrumentID, providerKey, providerSymbol, nullableEmpty(market), nullableEmpty(currency), formatTimestamp(at), formatTimestamp(at)); err != nil {
			return 0, false, err
		}
		return 1, true, nil
	}
	if err != nil {
		return 0, false, err
	}
	// Binding revisions identify a provider-symbol revision. Market/currency
	// metadata may be learned later (for example, on the first history fetch)
	// without creating a second economic route for the same symbol.
	if currentSymbol == providerSymbol {
		return revision, false, nil
	}
	next := revision + 1
	if _, err := tx.ExecContext(ctx, `UPDATE instrument_provider_bindings SET provider_symbol = ?, market = ?, currency = ?, binding_revision = ?, effective_from = ?, updated_at = ? WHERE instrument_id = ? AND provider_key = ?`, providerSymbol, nullableEmpty(market), nullableEmpty(currency), next, formatTimestamp(at), formatTimestamp(at), instrumentID, providerKey); err != nil {
		return 0, false, err
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO instrument_provider_binding_revisions(instrument_id, provider_key, binding_revision, provider_symbol, market, currency, enabled, effective_from, created_at) VALUES(?, ?, ?, ?, ?, ?, 1, ?, ?)`, instrumentID, providerKey, next, providerSymbol, nullableEmpty(market), nullableEmpty(currency), formatTimestamp(at), formatTimestamp(at)); err != nil {
		return 0, false, err
	}
	return next, true, nil
}

func markInstrumentBindingHistoryDirtyTx(ctx context.Context, tx *sql.Tx, instrumentID domain.InstrumentID, at time.Time) error {
	var householdID, timezone string
	if err := tx.QueryRowContext(ctx, `SELECT i.household_id, o.timezone FROM instruments i JOIN history_origins o ON o.household_id = i.household_id WHERE i.id = ?`, instrumentID.String()).Scan(&householdID, &timezone); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil
		}
		return err
	}
	parsedHouseholdID, err := domain.ParseHouseholdID(householdID)
	if err != nil {
		return err
	}
	return markHistoryDirtyTx(ctx, tx, parsedHouseholdID, observationEffectiveDate(at, timezone), timezone, at)
}

func (r *Repository) ListInstrumentProviderBindingRevisions(ctx context.Context, householdID domain.HouseholdID) ([]domain.InstrumentProviderBindingRevision, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	facts, err := listInstrumentProviderBindingRevisionsQuery(ctx, tx, householdID)
	if err != nil {
		return nil, err
	}
	return facts, tx.Commit()
}

func listInstrumentProviderBindingRevisionsQuery(ctx context.Context, query queryer, householdID domain.HouseholdID) ([]domain.InstrumentProviderBindingRevision, error) {
	rows, err := query.QueryContext(ctx, `
		SELECT b.instrument_id, b.provider_key, b.provider_symbol, b.market, b.currency,
		       b.enabled, b.binding_revision, b.effective_from, b.created_at
		FROM instrument_provider_binding_revisions b
		JOIN instruments i ON i.id = b.instrument_id
		WHERE i.household_id = ?
		ORDER BY b.instrument_id, b.effective_from, b.created_at, b.binding_revision, b.provider_key`, householdID.String())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := make([]domain.InstrumentProviderBindingRevision, 0)
	for rows.Next() {
		var instrumentID, providerKey, providerSymbol string
		var market, currency sql.NullString
		var enabled, revision int
		var effectiveFrom, createdAt string
		if err := rows.Scan(&instrumentID, &providerKey, &providerSymbol, &market, &currency, &enabled, &revision, &effectiveFrom, &createdAt); err != nil {
			return nil, err
		}
		parsedInstrumentID, err := domain.ParseInstrumentID(instrumentID)
		if err != nil {
			return nil, err
		}
		parsedEffectiveFrom, err := time.Parse(time.RFC3339Nano, effectiveFrom)
		if err != nil {
			return nil, &domain.Error{Code: domain.ErrIntegrity, Field: "effectiveFrom", Message: "stored provider binding timestamp is invalid"}
		}
		parsedCreatedAt, err := time.Parse(time.RFC3339Nano, createdAt)
		if err != nil {
			return nil, &domain.Error{Code: domain.ErrIntegrity, Field: "createdAt", Message: "stored provider binding timestamp is invalid"}
		}
		parsedCurrency := domain.CurrencyCode(strings.TrimSpace(currency.String))
		if parsedCurrency != "" {
			parsedCurrency, err = domain.ParseCurrency(parsedCurrency.String())
			if err != nil {
				return nil, err
			}
		}
		result = append(result, domain.InstrumentProviderBindingRevision{
			InstrumentID: parsedInstrumentID, ProviderKey: strings.TrimSpace(providerKey), ProviderSymbol: strings.TrimSpace(providerSymbol),
			Market: strings.TrimSpace(market.String), Currency: parsedCurrency, Enabled: enabled != 0, BindingRevision: revision,
			EffectiveFrom: parsedEffectiveFrom.UTC(), CreatedAt: parsedCreatedAt.UTC(),
		})
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	return appendProviderSelectionsQuery(ctx, query, householdID, result)
}

func appendProviderSelectionsQuery(ctx context.Context, query queryer, householdID domain.HouseholdID, facts []domain.InstrumentProviderBindingRevision) ([]domain.InstrumentProviderBindingRevision, error) {
	rows, err := query.QueryContext(ctx, `
		SELECT p.instrument_id, p.effective_at, p.created_at, c.value
		FROM app_configuration c
		JOIN instrument_preference_observations p ON p.id=substr(c.key, ?)
		JOIN instruments i ON i.id=p.instrument_id
		WHERE c.key GLOB ? AND i.household_id=? AND p.source_kind='provider'
		ORDER BY p.instrument_id, p.effective_at, p.created_at, p.id`, len(providerSelectionPrefix)+1, providerSelectionPrefix+"*", householdID.String())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	type definitionKey struct {
		id       domain.InstrumentID
		key      string
		revision int
	}
	var definitions map[definitionKey]int
	for rows.Next() {
		if definitions == nil {
			definitions = make(map[definitionKey]int, len(facts))
			for i, b := range facts {
				definitions[definitionKey{b.InstrumentID, b.ProviderKey, b.BindingRevision}] = i
			}
		}
		var id domain.InstrumentID
		var effective, created string
		var raw []byte
		if err := rows.Scan(&id, &effective, &created, &raw); err != nil {
			return nil, err
		}
		var choice providerSelection
		if err := jsoncodec.Unmarshal(raw, &choice); err != nil || choice.Order <= 0 {
			return nil, storedIntegrity("provider", "stored provider selection is invalid")
		}
		index, ok := definitions[definitionKey{id, choice.ProviderKey, choice.BindingRevision}]
		if !ok {
			return nil, storedIntegrity("provider", "stored provider selection has no matching definition")
		}
		binding := facts[index]
		binding.SelectionOrder = choice.Order
		binding.EffectiveFrom, err = time.Parse(time.RFC3339Nano, effective)
		if err != nil {
			return nil, storedIntegrity("effectiveAt", "stored provider selection timestamp is invalid")
		}
		binding.CreatedAt, err = time.Parse(time.RFC3339Nano, created)
		if err != nil {
			return nil, storedIntegrity("createdAt", "stored provider selection timestamp is invalid")
		}
		facts = append(facts, binding)
	}
	return facts, rows.Err()
}
