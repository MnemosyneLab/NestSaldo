package sqlite

import (
	"context"
	"database/sql"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func (r *Repository) ListInstrumentHistoryCoverage(ctx context.Context, householdID domain.HouseholdID) ([]domain.InstrumentHistoryCoverage, error) {
	return listInstrumentHistoryCoverageQuery(ctx, r.database.SQL, householdID)
}

func listInstrumentHistoryCoverageQuery(ctx context.Context, query queryer, householdID domain.HouseholdID) ([]domain.InstrumentHistoryCoverage, error) {
	return listInstrumentHistoryCoverageForRouteSet(ctx, query, householdID, false, nil)
}

// ListHistoricalInstrumentHistoryCoverage includes every enabled effective
// provider-binding revision, independently of the instrument's current quote
// source. The repair planner intentionally uses the current-route method
// above, while historical replay needs the older route facts that were valid
// before a symbol, provider, or source change.
func (r *Repository) ListHistoricalInstrumentHistoryCoverage(ctx context.Context, householdID domain.HouseholdID) ([]domain.InstrumentHistoryCoverage, error) {
	return listHistoricalInstrumentHistoryCoverageQuery(ctx, r.database.SQL, householdID)
}

func listHistoricalInstrumentHistoryCoverageQuery(ctx context.Context, query queryer, householdID domain.HouseholdID) ([]domain.InstrumentHistoryCoverage, error) {
	return listInstrumentHistoryCoverageForRouteSet(ctx, query, householdID, true, nil)
}

func listInstrumentHistoryCoverageForRouteSet(ctx context.Context, query queryer, householdID domain.HouseholdID, includeHistoricalRoutes bool, opening *openingMarketScope) ([]domain.InstrumentHistoryCoverage, error) {
	if opening != nil && (!opening.hasInstruments || opening.priceSince == "") {
		return nil, nil
	}
	var openingInstrumentFilter string
	if opening != nil {
		openingInstrumentFilter = " AND i.id IN (SELECT value FROM json_each(?3))"
	}
	statement := `
		SELECT i.id,
		       COALESCE(NULLIF(b.provider_key, ''), i.provider_key, ''),
		       COALESCE(NULLIF(b.provider_symbol, ''), i.provider_symbol, ''),
		       COALESCE(NULLIF(b.market, ''), i.market_code, ''),
		       i.quote_currency,
		       COALESCE(b.binding_revision, 0),
		       COALESCE((SELECT q.source_policy_version
		                 FROM instrument_observation_slots s
		                 JOIN instrument_quotes q ON q.id = s.quote_id
		                 WHERE s.instrument_id = i.id
		                   AND s.provider_key = COALESCE(NULLIF(b.provider_key, ''), i.provider_key, '')
		                   AND s.binding_revision = COALESCE(b.binding_revision, 0)
		                   AND s.observation_kind = 'close'
		                 ORDER BY q.fetched_at DESC LIMIT 1), ''),
		       i.instrument_type
		FROM instruments i
		LEFT JOIN instrument_provider_bindings b ON b.instrument_id = i.id
		  AND b.provider_key = i.provider_key
		  AND b.enabled = 1
		WHERE i.household_id = ?
		  AND i.quote_source = 'provider'
		ORDER BY i.id`
	if includeHistoricalRoutes {
		// Historical replay must keep every enabled provider route that was
		// valid on a closed date, even after the instrument's current source
		// switches to manual. Current-route planning above still requires
		// quote_source='provider'. Empty provider keys are excluded so a
		// never-bound manual instrument does not appear as a provider route.
		statement = `
		WITH routes AS (
			SELECT i.id,
			       COALESCE(NULLIF(b.provider_key, ''), i.provider_key, '') AS provider_key,
			       COALESCE(NULLIF(b.provider_symbol, ''), i.provider_symbol, '') AS provider_symbol,
			       COALESCE(NULLIF(b.market, ''), i.market_code, '') AS market,
			       i.quote_currency AS quote_currency,
			       COALESCE(b.binding_revision, 0) AS binding_revision,
			       i.instrument_type AS instrument_type
			FROM instruments i
			LEFT JOIN instrument_provider_bindings b ON b.instrument_id = i.id
			  AND b.provider_key = i.provider_key
			  AND b.enabled = 1
			WHERE i.household_id = ?1` + openingInstrumentFilter + `
			  AND COALESCE(NULLIF(b.provider_key, ''), i.provider_key, '') <> ''
			UNION
			SELECT i.id, b.provider_key, b.provider_symbol,
			       COALESCE(NULLIF(b.market, ''), i.market_code, ''),
			       i.quote_currency, b.binding_revision, i.instrument_type
			FROM instruments i
			JOIN instrument_provider_binding_revisions b ON b.instrument_id = i.id
			WHERE i.household_id = ?2` + openingInstrumentFilter + `
			  AND b.enabled = 1
			  AND TRIM(b.provider_key) <> ''
		)
		SELECT r.id, r.provider_key, r.provider_symbol, r.market, r.quote_currency, r.binding_revision,
		       COALESCE((SELECT q.source_policy_version
		                 FROM instrument_observation_slots s
		                 JOIN instrument_quotes q ON q.id = s.quote_id
		                 WHERE s.instrument_id = r.id
		                   AND s.provider_key = r.provider_key
		                   AND s.binding_revision = r.binding_revision
		                   AND s.observation_kind = 'close'
		                 ORDER BY q.fetched_at DESC LIMIT 1), ''),
		       r.instrument_type
		FROM routes r
		ORDER BY r.id, r.provider_key, r.binding_revision`
	}
	args := []any{householdID.String()}
	if includeHistoricalRoutes {
		args = append(args, householdID.String())
	}
	var first, last string
	if opening != nil {
		args = append(args, opening.instrumentIDs)
		first, last = opening.priceSince, opening.marketDate
	}
	rows, err := query.QueryContext(ctx, statement, args...)
	if err != nil {
		return nil, err
	}
	seeds := make([]domain.InstrumentHistoryCoverage, 0)
	for rows.Next() {
		var item domain.InstrumentHistoryCoverage
		var id, key, symbol, market, currency, policy, instrumentType string
		if err := rows.Scan(&id, &key, &symbol, &market, &currency, &item.BindingRevision, &policy, &instrumentType); err != nil {
			_ = rows.Close()
			return nil, err
		}
		parsed, parseErr := domain.ParseInstrumentID(id)
		if parseErr != nil {
			_ = rows.Close()
			return nil, parseErr
		}
		item.InstrumentID = parsed
		item.ProviderKey = strings.TrimSpace(key)
		item.ProviderSymbol = strings.TrimSpace(symbol)
		item.Market = strings.TrimSpace(market)
		item.QuoteCurrency = domain.CurrencyCode(currency)
		item.InstrumentType = strings.TrimSpace(instrumentType)
		item.SourcePolicyVersion = instrumentHistorySourcePolicy(item.ProviderKey, policy)
		seeds = append(seeds, item)
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	result := make([]domain.InstrumentHistoryCoverage, 0, len(seeds))
	for _, item := range seeds {
		closes, fetchedAt, closeErr := listCloseMarketDates(ctx, query, item.InstrumentID.String(), item.ProviderKey, item.BindingRevision, item.SourcePolicyVersion, first, last)
		if closeErr != nil {
			return nil, closeErr
		}
		item.CloseMarketDates = closes
		item.CloseFetchedAt = fetchedAt
		noObs, expires, checked, coverageErr := listNoObservationCoverage(ctx, query, item.InstrumentID.String(), householdID.String(), item.ProviderKey, item.BindingRevision, item.SourcePolicyVersion, first, last)
		if coverageErr != nil {
			return nil, coverageErr
		}
		unverified, unverifiedErr := listUnverifiedCoverage(ctx, query, "instrument", item.InstrumentID.String(), householdID.String(), item.ProviderKey, item.BindingRevision, item.SourcePolicyVersion, first, last)
		if unverifiedErr != nil {
			return nil, unverifiedErr
		}
		item.NoObservationDates = noObs
		item.NoObservationExpiresAt = expires
		item.NoObservationCheckedAt = checked
		item.UnverifiedDates = unverified
		result = append(result, item)
	}
	var closures []domain.InstrumentClosure
	if opening == nil {
		closures, err = listAgentClosuresQuery(ctx, query, householdID)
		if err != nil {
			return nil, err
		}
	} else {
		closures = opening.closures
	}
	for _, c := range closures {
		if opening != nil && (c.Date < first || c.Date > last) {
			continue
		}
		for i := range result {
			if result[i].InstrumentID == c.InstrumentID {
				result[i].ClosedDates = append(result[i].ClosedDates, c.Date)
			}
		}
		if includeHistoricalRoutes {
			result = append(result, domain.InstrumentHistoryCoverage{InstrumentID: c.InstrumentID, ClosedDates: []string{c.Date}})
		}
	}
	return result, nil
}

func instrumentHistorySourcePolicy(providerKey, observedPolicy string) string {
	switch strings.ToLower(strings.TrimSpace(providerKey)) {
	case domain.CoinGeckoProviderKey:
		return domain.CoinGeckoDailyPriceBasis
	case domain.YahooFinanceProviderKey:
		return domain.YahooRawClosePriceBasis
	default:
		return strings.TrimSpace(observedPolicy)
	}
}

func listCloseMarketDates(ctx context.Context, query queryer, instrumentID, providerKey string, bindingRevision int, policy, first, last string) ([]string, map[string]time.Time, error) {
	const route = `s.instrument_id = ?1 AND s.provider_key = ?2 AND s.binding_revision = ?3 AND s.source_policy_version = ?4 AND s.observation_kind = ?5`
	statement := `SELECT s.market_date, s.updated_at FROM instrument_observation_slots s
		JOIN instrument_quotes q ON q.id = s.quote_id WHERE ` + route
	args := []any{instrumentID, providerKey, bindingRevision, policy, observationKindClose}
	if first != "" {
		// Inferred equity closures need evidence on both sides of a date.
		// One valid close beyond each edge suffices for that comparison.
		const verifiedDates = ` FROM instrument_observation_slots s
			JOIN instrument_quotes q ON q.id = s.quote_id WHERE ` + route
		statement += ` AND (s.market_date BETWEEN ?6 AND ?7
			OR s.market_date = (SELECT MAX(s.market_date)` + verifiedDates + ` AND s.market_date < ?6)
			OR s.market_date = (SELECT MIN(s.market_date)` + verifiedDates + ` AND s.market_date > ?7))`
		args = append(args, first, last)
	}
	rows, err := query.QueryContext(ctx, statement+` ORDER BY s.market_date`, args...)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()
	dates := make([]string, 0)
	fetched := map[string]time.Time{}
	for rows.Next() {
		var date string
		var fetchedAt sql.NullString
		if err := rows.Scan(&date, &fetchedAt); err != nil {
			return nil, nil, err
		}
		dates = append(dates, date)
		if parsed, parseErr := parseTimePtr(fetchedAt); parseErr != nil {
			return nil, nil, parseErr
		} else if parsed != nil {
			fetched[date] = parsed.UTC()
		}
	}
	return dates, fetched, rows.Err()
}

func (r *Repository) ListFXHistoryCoverage(ctx context.Context, householdID domain.HouseholdID) ([]domain.FXHistoryCoverage, error) {
	return listFXHistoryCoverageQuery(ctx, r.database.SQL, householdID)
}

func listFXHistoryCoverageQuery(ctx context.Context, query queryer, householdID domain.HouseholdID) ([]domain.FXHistoryCoverage, error) {
	return listFXHistoryCoverageScoped(ctx, query, householdID, nil)
}

func listFXHistoryCoverageScoped(ctx context.Context, query queryer, householdID domain.HouseholdID, opening *openingMarketScope) ([]domain.FXHistoryCoverage, error) {
	var slotScope, statusScope string
	var scopeArgs []any
	if opening != nil {
		if !opening.hasFX || opening.fxSince == "" {
			return nil, nil
		}
		slotScope = " AND (s.base_currency || '/' || s.quote_currency) IN (SELECT value FROM json_each(?3)) AND s.market_date BETWEEN ?4 AND ?5"
		statusScope = " AND trim(target_id) IN (SELECT value FROM json_each(?3)) AND effective_date BETWEEN ?4 AND ?5"
		scopeArgs = []any{opening.fxTargets, opening.fxSince, opening.marketDate}
	}
	rows, err := query.QueryContext(ctx, `
		SELECT s.base_currency, s.quote_currency, s.provider_key, s.source_policy_version, s.market_date, s.updated_at
		FROM fx_observation_slots s
		JOIN fx_quotes q ON q.id = s.quote_id
		WHERE s.household_id = ?1 AND s.observation_kind = ?2`+slotScope+`
		ORDER BY s.base_currency, s.quote_currency, s.provider_key, s.source_policy_version, s.market_date`, append([]any{householdID.String(), observationKindDailyReference}, scopeArgs...)...)
	if err != nil {
		return nil, err
	}
	byKey := map[string]*domain.FXHistoryCoverage{}
	order := make([]string, 0)
	for rows.Next() {
		var base, quote, provider, policy, marketDate string
		var fetchedAt sql.NullString
		if err := rows.Scan(&base, &quote, &provider, &policy, &marketDate, &fetchedAt); err != nil {
			_ = rows.Close()
			return nil, err
		}
		key := fxCoverageKey(base, quote, provider, policy)
		item, ok := byKey[key]
		if !ok {
			parsedBase, baseErr := domain.ParseSupportedCurrency(base)
			if baseErr != nil {
				_ = rows.Close()
				return nil, baseErr
			}
			parsedQuote, quoteErr := domain.ParseSupportedCurrency(quote)
			if quoteErr != nil {
				_ = rows.Close()
				return nil, quoteErr
			}
			item = &domain.FXHistoryCoverage{BaseCurrency: parsedBase, QuoteCurrency: parsedQuote, ProviderKey: strings.TrimSpace(provider), SourcePolicyVersion: strings.TrimSpace(policy), DailyReferenceFetchedAt: map[string]time.Time{}, NoObservationExpiresAt: map[string]time.Time{}, NoObservationCheckedAt: map[string]time.Time{}}
			byKey[key] = item
			order = append(order, key)
		}
		item.DailyReferenceDates = append(item.DailyReferenceDates, marketDate)
		if parsed, parseErr := parseTimePtr(fetchedAt); parseErr != nil {
			_ = rows.Close()
			return nil, parseErr
		} else if parsed != nil {
			item.DailyReferenceFetchedAt[marketDate] = parsed.UTC()
		}
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	noObsRows, err := query.QueryContext(ctx, `
		SELECT target_id, provider_key, source_policy_version, effective_date, expires_at, checked_at
		FROM market_data_day_status
		WHERE household_id = ?1 AND target_type = 'fx' AND status = ?2`+statusScope+`
		ORDER BY target_id, provider_key, source_policy_version, effective_date`, append([]any{householdID.String(), coverageStatusNoObservation}, scopeArgs...)...)
	if err != nil {
		return nil, err
	}
	defer noObsRows.Close()
	for noObsRows.Next() {
		var targetID, provider, policy, date string
		var expiresAt, checkedAt sql.NullString
		if err := noObsRows.Scan(&targetID, &provider, &policy, &date, &expiresAt, &checkedAt); err != nil {
			return nil, err
		}
		key := fxCoverageKeyFromTarget(targetID, provider, policy)
		item, ok := byKey[key]
		if !ok {
			parts := strings.Split(strings.TrimSpace(targetID), "/")
			if len(parts) != 2 {
				continue
			}
			parsedBase, baseErr := domain.ParseSupportedCurrency(parts[0])
			if baseErr != nil {
				return nil, baseErr
			}
			parsedQuote, quoteErr := domain.ParseSupportedCurrency(parts[1])
			if quoteErr != nil {
				return nil, quoteErr
			}
			item = &domain.FXHistoryCoverage{BaseCurrency: parsedBase, QuoteCurrency: parsedQuote, ProviderKey: strings.TrimSpace(provider), SourcePolicyVersion: strings.TrimSpace(policy), DailyReferenceFetchedAt: map[string]time.Time{}, NoObservationExpiresAt: map[string]time.Time{}, NoObservationCheckedAt: map[string]time.Time{}}
			byKey[key] = item
			order = append(order, key)
		}
		item.NoObservationDates = append(item.NoObservationDates, date)
		if parsed, parseErr := parseTimePtr(expiresAt); parseErr != nil {
			return nil, parseErr
		} else if parsed != nil {
			item.NoObservationExpiresAt[date] = parsed.UTC()
		}
		if parsed, parseErr := parseTimePtr(checkedAt); parseErr != nil {
			return nil, parseErr
		} else if parsed != nil {
			item.NoObservationCheckedAt[date] = parsed.UTC()
		}
	}
	if err := noObsRows.Err(); err != nil {
		return nil, err
	}
	unverifiedRows, err := query.QueryContext(ctx, `
		SELECT target_id, provider_key, source_policy_version, effective_date
		FROM market_data_day_status
		WHERE household_id = ?1 AND target_type = 'fx' AND status <> ?2`+statusScope+`
		ORDER BY target_id, provider_key, source_policy_version, effective_date`, append([]any{householdID.String(), coverageStatusNoObservation}, scopeArgs...)...)
	if err != nil {
		return nil, err
	}
	defer unverifiedRows.Close()
	for unverifiedRows.Next() {
		var targetID, provider, policy, date string
		if err := unverifiedRows.Scan(&targetID, &provider, &policy, &date); err != nil {
			return nil, err
		}
		key := fxCoverageKeyFromTarget(targetID, provider, policy)
		item, ok := byKey[key]
		if !ok {
			parts := strings.Split(strings.TrimSpace(targetID), "/")
			if len(parts) != 2 {
				continue
			}
			parsedBase, baseErr := domain.ParseSupportedCurrency(parts[0])
			if baseErr != nil {
				return nil, baseErr
			}
			parsedQuote, quoteErr := domain.ParseSupportedCurrency(parts[1])
			if quoteErr != nil {
				return nil, quoteErr
			}
			item = &domain.FXHistoryCoverage{BaseCurrency: parsedBase, QuoteCurrency: parsedQuote, ProviderKey: strings.TrimSpace(provider), SourcePolicyVersion: strings.TrimSpace(policy), DailyReferenceFetchedAt: map[string]time.Time{}, NoObservationExpiresAt: map[string]time.Time{}, NoObservationCheckedAt: map[string]time.Time{}}
			byKey[key] = item
			order = append(order, key)
		}
		item.UnverifiedDates = append(item.UnverifiedDates, date)
	}
	if err := unverifiedRows.Err(); err != nil {
		return nil, err
	}
	result := make([]domain.FXHistoryCoverage, 0, len(order))
	for _, key := range order {
		result = append(result, *byKey[key])
	}
	return result, nil
}

func fxCoverageKey(base, quote, provider, policy string) string {
	return strings.TrimSpace(base) + "/" + strings.TrimSpace(quote) + ":" + strings.TrimSpace(provider) + ":" + strings.TrimSpace(policy)
}

func fxCoverageKeyFromTarget(target, provider, policy string) string {
	return strings.TrimSpace(target) + ":" + strings.TrimSpace(provider) + ":" + strings.TrimSpace(policy)
}

func listNoObservationCoverage(ctx context.Context, query queryer, instrumentID, householdID, providerKey string, bindingRevision int, policy, first, last string) ([]string, map[string]time.Time, map[string]time.Time, error) {
	statement := `SELECT effective_date, expires_at, checked_at FROM market_data_day_status
		WHERE target_type = 'instrument' AND target_id = ? AND household_id = ? AND provider_key = ? AND binding_revision = ? AND source_policy_version = ? AND status = ?`
	args := []any{instrumentID, householdID, providerKey, bindingRevision, policy, coverageStatusNoObservation}
	if first != "" {
		statement += " AND effective_date BETWEEN ? AND ?"
		args = append(args, first, last)
	}
	rows, err := query.QueryContext(ctx, statement+` ORDER BY effective_date`, args...)
	if err != nil {
		return nil, nil, nil, err
	}
	defer rows.Close()
	dates := make([]string, 0)
	expires := map[string]time.Time{}
	checked := map[string]time.Time{}
	for rows.Next() {
		var date string
		var expiresAt, checkedAt sql.NullString
		if err := rows.Scan(&date, &expiresAt, &checkedAt); err != nil {
			return nil, nil, nil, err
		}
		dates = append(dates, date)
		if parsed, parseErr := parseTimePtr(expiresAt); parseErr != nil {
			return nil, nil, nil, parseErr
		} else if parsed != nil {
			expires[date] = parsed.UTC()
		}
		if parsed, parseErr := parseTimePtr(checkedAt); parseErr != nil {
			return nil, nil, nil, parseErr
		} else if parsed != nil {
			checked[date] = parsed.UTC()
		}
	}
	return dates, expires, checked, rows.Err()
}

func listUnverifiedCoverage(ctx context.Context, query queryer, targetType, targetID, householdID, providerKey string, bindingRevision int, policy, first, last string) ([]string, error) {
	statement := `SELECT effective_date FROM market_data_day_status
		WHERE target_type = ? AND target_id = ? AND household_id = ? AND provider_key = ? AND binding_revision = ? AND source_policy_version = ? AND status <> ?`
	args := []any{targetType, targetID, householdID, providerKey, bindingRevision, policy, coverageStatusNoObservation}
	if first != "" {
		statement += " AND effective_date BETWEEN ? AND ?"
		args = append(args, first, last)
	}
	rows, err := query.QueryContext(ctx, statement+` ORDER BY effective_date`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	dates := make([]string, 0)
	for rows.Next() {
		var date string
		if err := rows.Scan(&date); err != nil {
			return nil, err
		}
		dates = append(dates, date)
	}
	return dates, rows.Err()
}
