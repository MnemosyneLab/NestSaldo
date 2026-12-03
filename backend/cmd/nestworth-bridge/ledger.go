package main

/*
#include "NestworthLedger.h"
*/
import "C"

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/quote"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/history"
)

func respondLedger(handle C.uint64_t, out *C.nw_buffer, operation func(*history.Service) (any, error)) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return operation(s.ledger)
		})
	})
}

//export nw_ledger_list
func nw_ledger_list(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return respondLedger(handle, out, func(service *history.Service) (any, error) {
		var request history.ActivityQueryRequest
		if err := readJSONRequest(payload, &request); err != nil {
			return nil, err
		}
		return service.ListActivityPage(context.Background(), request)
	})
}

//export nw_ledger_detail
func nw_ledger_detail(handle C.uint64_t, id C.nw_text, out *C.nw_buffer) C.int32_t {
	return respondLedger(handle, out, func(service *history.Service) (any, error) {
		value, err := readText(id, 128, "activityId")
		if err != nil {
			return nil, err
		}
		return service.LedgerDetail(context.Background(), value)
	})
}

//export nw_ledger_options
func nw_ledger_options(handle C.uint64_t, out *C.nw_buffer) C.int32_t {
	return respondLedger(handle, out, func(service *history.Service) (any, error) {
		return service.LedgerOptions(context.Background())
	})
}

//export nw_ledger_preview
func nw_ledger_preview(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return respondLedger(handle, out, func(service *history.Service) (any, error) {
		var request history.LedgerPreviewRequest
		if err := readJSONRequest(payload, &request); err != nil {
			return nil, err
		}
		return service.PreviewLedgerChange(context.Background(), request)
	})
}

//export nw_ledger_confirm
func nw_ledger_confirm(handle C.uint64_t, planID C.nw_text, out *C.nw_buffer) C.int32_t {
	return respondLedger(handle, out, func(service *history.Service) (any, error) {
		id, err := readText(planID, 128, "planId")
		if err != nil {
			return nil, err
		}
		return service.ConfirmLedgerChange(context.Background(), id)
	})
}

//export nw_ledger_discard
func nw_ledger_discard(handle C.uint64_t, planID C.nw_text, out *C.nw_buffer) C.int32_t {
	return respondLedger(handle, out, func(service *history.Service) (any, error) {
		id, err := readText(planID, 128, "planId")
		if err != nil {
			return nil, err
		}
		service.DiscardLedgerPlan(id)
		return nil, nil
	})
}

//export nw_ledger_entry_quote
func nw_ledger_entry_quote(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request application.EntryQuoteRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return quote.NewService(s.app).EntryQuote(context.Background(), request)
		})
	})
}
