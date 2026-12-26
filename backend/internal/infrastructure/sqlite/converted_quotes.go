package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// Recalculation can legitimately restore an earlier value/timestamp. Deduplicate
// against the current version, rather than any quote that ever had that value.
func appendConvertedInstrumentQuoteTx(ctx context.Context, tx *sql.Tx, quote domain.InstrumentQuote, rawAt time.Time) (bool, error) {
	var id, value, quotedAt, evidence string
	var delayed, revision, binding int
	// Continue the conversion sequence for eligible legacy rows. A new
	// versioned fact must outrank them even if the raw time has not changed.
	err := tx.QueryRowContext(ctx, `SELECT q.id, q.unit_price, q.quoted_at, q.conversion_json, q.delayed, COALESCE(q.revision, 1), COALESCE(q.binding_revision, 0)
		FROM instrument_quotes q WHERE q.instrument_id = ? AND q.currency = ? AND q.source_kind = ? AND lower(trim(q.source_key)) = ?
		AND `+currentQuoteBindingRevision+` = ? AND q.observation_kind IN ('', 'realtime') AND (`+metalRawQuoteKeySQL("q")+`) = ?
		ORDER BY q.revision DESC, q.created_at DESC, q.id DESC LIMIT 1`,
		quote.InstrumentID.String(), quote.Currency.String(), string(quote.SourceKind), quote.SourceKey, quote.BindingRevision, rawAt.Format(time.RFC3339Nano)).Scan(&id, &value, &quotedAt, &evidence, &delayed, &revision, &binding)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}
	if err == nil && binding == quote.BindingRevision && value == quote.UnitPrice.Canonical() && quotedAt == formatTimestamp(quote.QuotedAt) && evidence == quote.ConversionJSON && delayed == boolValue(quote.Delayed) {
		_, err = tx.ExecContext(ctx, `UPDATE instrument_quotes SET fetched_at = ? WHERE id = ?`, formatTimestamp(quote.CreatedAt), id)
		return false, err
	}
	err = insertLatestInstrumentQuoteTx(ctx, tx, quote, revision+1)
	return err == nil, err
}
