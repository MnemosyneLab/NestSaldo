package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// A correction can restore an earlier value. Compare only the current version
// at the provider timestamp. For metals the raw timestamp stays fixed even
// when the exchange rate moves the converted quote's timestamp.
func appendRealtimeInstrumentQuoteTx(ctx context.Context, tx *sql.Tx, quote domain.InstrumentQuote) (bool, error) {
	at := formatTimestamp(quote.QuotedAt)
	timestamp := `q.quoted_at = ? AND (` + metalRawQuoteKeySQL("q") + `) = ''`
	if rawAt, converted := domain.MetalConversionRawQuotedAt(quote.ConversionJSON); converted {
		at = rawAt.Format(time.RFC3339Nano)
		timestamp = `(` + metalRawQuoteKeySQL("q") + `) = ?`
	}
	var id, value, quotedAt, evidence string
	var delayed, revision, binding int
	// Continue the revision sequence of compatible legacy rows, but always
	// record a fresh, explicitly bound observation when upgrading.
	err := tx.QueryRowContext(ctx, `SELECT q.id, q.unit_price, q.quoted_at, COALESCE(q.conversion_json, ''), q.delayed, q.revision, COALESCE(q.binding_revision, 0)
		FROM instrument_quotes q WHERE q.instrument_id = ? AND q.currency = ? AND q.source_kind = ? AND lower(trim(q.source_key)) = ?
		AND `+currentQuoteBindingRevision+` = ? AND q.observation_kind IN ('', 'realtime') AND `+timestamp+`
		ORDER BY q.revision DESC, q.created_at DESC, q.id DESC LIMIT 1`,
		quote.InstrumentID.String(), quote.Currency.String(), string(quote.SourceKind), quote.SourceKey, quote.BindingRevision, at).Scan(&id, &value, &quotedAt, &evidence, &delayed, &revision, &binding)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}
	if err == nil && binding == quote.BindingRevision && value == quote.UnitPrice.Canonical() && quotedAt == formatTimestamp(quote.QuotedAt) && evidence == quote.ConversionJSON && delayed == boolValue(quote.Delayed) {
		_, err = tx.ExecContext(ctx, `UPDATE instrument_quotes SET fetched_at = ? WHERE id = ?`, formatTimestamp(quote.CreatedAt), id)
		return false, err
	}
	err = insertLatestInstrumentQuoteTx(ctx, tx, quote, revision+1, id)
	return err == nil, err
}

func appendLatestFXQuoteTx(ctx context.Context, tx *sql.Tx, quote domain.FXQuote) (bool, error) {
	// Selection uses one unordered pair. A direction change is a distinct
	// observation even if the new rate happens to be the reciprocal.
	base, counter := quote.BaseCurrency.String(), quote.QuoteCurrency.String()
	var id, previousBase, rate string
	var delayed, revision int
	err := tx.QueryRowContext(ctx, `SELECT id, base_currency, rate, delayed, revision FROM fx_quotes
		WHERE household_id = ? AND (base_currency, quote_currency) IN ((?, ?), (?, ?))
		AND source_kind = ? AND lower(trim(source_key)) = lower(trim(?)) AND observation_kind IN ('', 'latest') AND quoted_at = ?
		ORDER BY revision DESC, created_at DESC, id DESC LIMIT 1`,
		quote.HouseholdID.String(), base, counter, counter, base, string(quote.SourceKind), quote.SourceKey, formatTimestamp(quote.QuotedAt)).
		Scan(&id, &previousBase, &rate, &delayed, &revision)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}
	if err == nil && previousBase == base && rate == quote.Rate.Canonical() && delayed == boolValue(quote.Delayed) {
		_, err = tx.ExecContext(ctx, `UPDATE fx_quotes SET fetched_at = ? WHERE id = ?`, formatTimestamp(quote.CreatedAt), id)
		return false, err
	}
	err = insertLatestFXQuoteTx(ctx, tx, quote, revision+1, id)
	return err == nil, err
}
