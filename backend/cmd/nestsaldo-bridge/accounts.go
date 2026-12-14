package main

/*
#include "NestSaldoAccounts.h"
*/
import "C"

import (
	"context"
	"io"
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/holding"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

func readJSONRequest(payload C.nestsaldo_text, request any) error {
	return readJSONRequestWithLimit(payload, 64<<10, request)
}

func readJSONRequestWithLimit(payload C.nestsaldo_text, max uint, request any) error {
	text, err := readText(payload, max, "request")
	if err != nil {
		return err
	}
	return decodeJSONRequest(text, request)
}

func decodeJSONRequest(text string, request any) error {
	text = strings.TrimSpace(text)
	invalid := failure("validation", "request", "expected one JSON request object with supported fields")
	if !strings.HasPrefix(text, "{") {
		return invalid
	}
	decoder := jsoncodec.NewCaseSensitiveDecoder(strings.NewReader(text))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(request); err != nil {
		return invalid
	}
	var trailing any
	if err := decoder.Decode(&trailing); err != io.EOF {
		return invalid
	}
	return nil
}

//export nestsaldo_accounts_list
func nestsaldo_accounts_list(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request account.AccountFilterRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return account.NewService(s.app).ListRows(context.Background(), request)
		})
	})
}

//export nestsaldo_accounts_grouped
func nestsaldo_accounts_grouped(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request account.GroupedListRequest
			// Native search matches localized labels and may return thousands of UUIDs.
			if err := readJSONRequestWithLimit(payload, 1<<20, &request); err != nil {
				return nil, err
			}
			return account.NewService(s.app).GroupedRows(context.Background(), request)
		})
	})
}

//export nestsaldo_account_detail
func nestsaldo_account_detail(handle C.uint64_t, id C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			rawID, err := readText(id, 128, "accountId")
			if err != nil {
				return nil, err
			}
			return account.NewService(s.app).Detail(context.Background(), rawID)
		})
	})
}

//export nestsaldo_account_cash_history
func nestsaldo_account_cash_history(handle C.uint64_t, id C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			rawID, err := readText(id, 128, "accountId")
			if err != nil {
				return nil, err
			}
			return holding.NewService(s.app).ListAccountCashValues(context.Background(), rawID)
		})
	})
}

//export nestsaldo_account_recent_cash_history
func nestsaldo_account_recent_cash_history(handle C.uint64_t, id C.nestsaldo_text, limit C.int32_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			rawID, err := readText(id, 128, "accountId")
			if err != nil {
				return nil, err
			}
			return holding.NewService(s.app).ListRecentAccountCashValues(context.Background(), rawID, int(limit))
		})
	})
}

//export nestsaldo_account_options
func nestsaldo_account_options(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return account.NewService(s.app).Options(context.Background())
		})
	})
}

//export nestsaldo_account_preview_ownership
func nestsaldo_account_preview_ownership(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(_ *managementSession) (any, error) {
			var request account.CreateAccountRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return account.PreviewOwnership(request)
		})
	})
}

//export nestsaldo_account_create
func nestsaldo_account_create(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request account.CreateAccountRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return account.NewService(s.app).CreateAccount(context.Background(), request)
		})
	})
}

//export nestsaldo_account_update
func nestsaldo_account_update(handle C.uint64_t, id, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			rawID, err := readText(id, 128, "accountId")
			if err != nil {
				return nil, err
			}
			var request account.UpdateAccountRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return account.NewService(s.app).UpdateAccount(context.Background(), rawID, request)
		})
	})
}

//export nestsaldo_account_set_archived
func nestsaldo_account_set_archived(handle C.uint64_t, id C.nestsaldo_text, archived C.uint8_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			rawID, err := readText(id, 128, "accountId")
			if err != nil {
				return nil, err
			}
			flag, err := readFlag(archived, "archived")
			if err != nil {
				return nil, err
			}
			return nil, account.NewService(s.app).ArchiveAccount(context.Background(), rawID, flag)
		})
	})
}
