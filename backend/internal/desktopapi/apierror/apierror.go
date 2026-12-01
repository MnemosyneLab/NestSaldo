// Package apierror defines structured errors for backend adapters.
package apierror

import (
	"errors"
	"fmt"
	"log/slog"
	"runtime"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
)

// WireError exposes a safe, structured error to API consumers.
type WireError struct {
	Code      string `json:"code"`
	Field     string `json:"field,omitempty"`
	Message   string `json:"message"`
	MaxLength int    `json:"maxLength,omitempty"`
}

// Error returns the JSON encoding of the wire error. Marshaling this
// fixed scalar-field shape never fails.
func (e *WireError) Error() string {
	if e == nil {
		return ""
	}
	b, err := jsoncodec.Marshal(e)
	if err != nil {
		return e.Message
	}
	return string(b)
}

// internalCode is the stable code used for any error that is not a
// *domain.Error, e.g. a programming bug or an unexpected infrastructure
// failure. It deliberately carries no underlying error text: a raw Go error
// string can contain a SQL fragment, a file path, or other detail that must
// never reach the frontend.
const internalCode = "internal"

// Wrap converts any error into the stable WireError shape. A *domain.Error
// (including one wrapped by fmt.Errorf/%w or errors.Join) keeps its
// Code/Field/Message; any other error becomes a generic "internal" error so
// no raw Go error string, SQL detail, stack trace, or file path ever
// reaches the frontend. Wrap(nil) returns nil.
func Wrap(err error) error {
	if err == nil {
		return nil
	}
	_, file, line, _ := runtime.Caller(1)
	var domainErr *domain.Error
	if errors.As(err, &domainErr) && domainErr != nil {
		slog.Warn("application request failed", "code", domainErr.Code, "caller", fmt.Sprintf("%s:%d", file, line))
		return &WireError{Code: string(domainErr.Code), Field: domainErr.Field, Message: domainErr.Message, MaxLength: domainErr.MaxLength}
	}
	slog.Error("application request failed", "code", internalCode, "error_type", fmt.Sprintf("%T", err), "caller", fmt.Sprintf("%s:%d", file, line))
	return &WireError{Code: internalCode, Message: "an unexpected error occurred"}
}

// Parse decodes the JSON representation returned by WireError.Error.
func Parse(message string) (*WireError, bool) {
	var parsed WireError
	if err := jsoncodec.Unmarshal([]byte(message), &parsed); err != nil {
		return nil, false
	}
	if parsed.Code == "" {
		return nil, false
	}
	return &parsed, true
}
