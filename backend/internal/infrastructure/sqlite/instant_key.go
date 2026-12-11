package sqlite

import (
	"database/sql/driver"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	modernsqlite "modernc.org/sqlite"
)

// Fixed-width UTC keys preserve instant order across imported offsets and
// fractional precision. SQLite's date functions round to milliseconds.
func instantKey(t time.Time) string {
	return t.UTC().Format("2006-01-02T15:04:05.000000000Z")
}

func init() {
	modernsqlite.MustRegisterDeterministicScalarFunction("nestsaldo_instant_key", 1, func(_ *modernsqlite.FunctionContext, args []driver.Value) (driver.Value, error) {
		raw, ok := args[0].(string)
		if !ok || raw == "" {
			return nil, nil
		}
		parsed, err := time.Parse(time.RFC3339Nano, raw)
		if err != nil {
			return nil, err
		}
		return instantKey(parsed), nil
	})
	modernsqlite.MustRegisterDeterministicScalarFunction("nestsaldo_metal_raw_key", 1, func(_ *modernsqlite.FunctionContext, args []driver.Value) (driver.Value, error) {
		raw, _ := args[0].(string)
		if parsed, ok := domain.MetalConversionRawQuotedAt(raw); ok {
			return instantKey(parsed), nil
		}
		return nil, nil
	})
}
