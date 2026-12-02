package main

/*
#include "NestworthAccounts.h"
*/
import "C"

import (
	"context"
	"io"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/holding"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
)

func readJSONRequest(payload C.nw_text, request any) error {
	text, err := readText(payload, 1<<16, "request")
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

//export nw_accounts_list
func nw_accounts_list(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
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

//export nw_accounts_grouped
func nw_accounts_grouped(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request account.GroupedListRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return account.NewService(s.app).GroupedRows(context.Background(), request)
		})
	})
}

//export nw_account_detail
func nw_account_detail(handle C.uint64_t, id C.nw_text, out *C.nw_buffer) C.int32_t {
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

//export nw_account_cash_history
func nw_account_cash_history(handle C.uint64_t, id C.nw_text, out *C.nw_buffer) C.int32_t {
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

//export nw_account_options
func nw_account_options(handle C.uint64_t, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return account.NewService(s.app).Options(context.Background())
		})
	})
}

//export nw_account_create
func nw_account_create(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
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

//export nw_account_update
func nw_account_update(handle C.uint64_t, id, payload C.nw_text, out *C.nw_buffer) C.int32_t {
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

//export nw_account_set_archived
func nw_account_set_archived(handle C.uint64_t, id C.nw_text, archived C.uint8_t, out *C.nw_buffer) C.int32_t {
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
