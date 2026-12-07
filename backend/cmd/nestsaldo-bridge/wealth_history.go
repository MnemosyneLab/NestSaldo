package main

/*
#include "NestSaldoWealthHistory.h"
*/
import "C"

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analytics"
)

func wealthHistoryResponse[Response any](handle C.uint64_t, out *C.nestsaldo_buffer,
	operation func(*analytics.Service, context.Context) (Response, error)) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return operation(analytics.NewService(s.app), context.Background())
		})
	})
}

func wealthHistoryJSON[Request, Response any](handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer,
	operation func(*analytics.Service, context.Context, Request) (Response, error)) C.int32_t {
	return wealthHistoryResponse(handle, out, func(s *analytics.Service, ctx context.Context) (any, error) {
		var request Request
		if err := readJSONRequest(payload, &request); err != nil {
			return nil, err
		}
		return operation(s, ctx, request)
	})
}

//export nestsaldo_wealth_history_context
func nestsaldo_wealth_history_context(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return wealthHistoryResponse(handle, out, (*analytics.Service).WealthHistoryContext)
}

//export nestsaldo_wealth_history_current
func nestsaldo_wealth_history_current(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return wealthHistoryResponse(handle, out, (*analytics.Service).WealthHistoryCurrent)
}

//export nestsaldo_wealth_history_overview
func nestsaldo_wealth_history_overview(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return wealthHistoryJSON(handle, payload, out, (*analytics.Service).WealthHistoryOverview)
}

//export nestsaldo_wealth_history_series
func nestsaldo_wealth_history_series(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return wealthHistoryJSON(handle, payload, out, (*analytics.Service).WealthHistorySeries)
}
