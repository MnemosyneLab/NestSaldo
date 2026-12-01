package main

import (
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/account"
)

func TestAccountBridgeAcceptsOnlyOneJSONRequestObject(t *testing.T) {
	var request account.AccountFilterRequest
	if err := decodeJSONRequest(`{"includeArchived":true}`, &request); err != nil || !request.IncludeArchived {
		t.Fatalf("valid request: %+v, %v", request, err)
	}
	for _, malformed := range []string{
		``, `null`, `[]`, `{"includeArchived":1}`, `{"IncludeArchived":true}`, `{"unexpected":true}`, `{ } { }`, `{"includeArchived":`,
	} {
		t.Run(malformed, func(t *testing.T) {
			var request account.AccountFilterRequest
			assertStartupError(t, decodeJSONRequest(malformed, &request), "validation", "request")
		})
	}
}
