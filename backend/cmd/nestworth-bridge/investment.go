package main

/*
#include "NestworthInvestment.h"
*/
import "C"

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/instrument"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/investment"
)

//export nw_investments_list
func nw_investments_list(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request investment.ListRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return investment.NewService(s.app).List(context.Background(), request)
		})
	})
}

//export nw_investment_detail
func nw_investment_detail(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request investment.DetailRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return investment.NewService(s.app).Detail(context.Background(), request)
		})
	})
}

//export nw_investment_create_instrument
func nw_investment_create_instrument(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request instrument.InstrumentRequest
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return investment.NewService(s.app).CreateInstrument(context.Background(), request)
		})
	})
}
