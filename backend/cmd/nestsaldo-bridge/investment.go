package main

/*
#include "NestSaldoInvestment.h"
*/
import "C"

import (
	"context"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/portfolio"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/instrument"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/investment"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/quote"
)

//export nestsaldo_investments_list
func nestsaldo_investments_list(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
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

//export nestsaldo_investment_detail
func nestsaldo_investment_detail(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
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

func investmentRequest[Request, Response any](handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer,
	operation func(*managementSession, context.Context, Request) (Response, error)) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			var request Request
			if err := readJSONRequest(payload, &request); err != nil {
				return nil, err
			}
			return operation(s, context.Background(), request)
		})
	})
}

//export nestsaldo_instrument_catalog
func nestsaldo_instrument_catalog(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return instrument.NewService(s.app).ManagementCatalog(context.Background())
		})
	})
}

type instrumentSaveRequest struct {
	InstrumentID string                       `json:"instrumentId,omitempty"`
	Input        instrument.InstrumentRequest `json:"input"`
}

//export nestsaldo_instrument_save
func nestsaldo_instrument_save(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return investmentRequest(handle, payload, out, func(s *managementSession, ctx context.Context, request instrumentSaveRequest) (any, error) {
		service := instrument.NewService(s.app)
		if request.InstrumentID == "" {
			return service.CreateInstrument(ctx, request.Input)
		}
		return service.UpdateInstrument(ctx, request.InstrumentID, request.Input)
	})
}

type instrumentArchiveRequest struct {
	InstrumentID string `json:"instrumentId"`
	Archived     bool   `json:"archived"`
}

//export nestsaldo_instrument_archive
func nestsaldo_instrument_archive(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return investmentRequest(handle, payload, out, func(s *managementSession, ctx context.Context, request instrumentArchiveRequest) (any, error) {
		return struct{}{}, instrument.NewService(s.app).ArchiveInstrument(ctx, request.InstrumentID, request.Archived)
	})
}

type instrumentClosedDateRequest struct {
	InstrumentID string `json:"instrumentId"`
	OperationID  string `json:"operationId"`
	Date         string `json:"date"`
}

//export nestsaldo_instrument_closed_date
func nestsaldo_instrument_closed_date(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return investmentRequest(handle, payload, out, func(s *managementSession, ctx context.Context, request instrumentClosedDateRequest) (any, error) {
		return quote.NewService(s.app).SetInstrumentClosedDate(ctx, request.OperationID, request.InstrumentID, request.Date)
	})
}

type instrumentPerformanceRequest struct {
	InstrumentID string `json:"instrumentId"`
	Days         int    `json:"days"`
}

//export nestsaldo_instrument_performance
func nestsaldo_instrument_performance(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return investmentRequest(handle, payload, out, func(s *managementSession, ctx context.Context, request instrumentPerformanceRequest) (any, error) {
		return quote.NewService(s.app).InstrumentQuotePerformanceSeries(ctx, request.InstrumentID, request.Days)
	})
}

//export nestsaldo_instrument_performance_returns
func nestsaldo_instrument_performance_returns(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return investmentRequest(handle, payload, out, func(s *managementSession, ctx context.Context, request instrumentPerformanceRequest) (any, error) {
		return quote.NewService(s.app).InstrumentQuoteReturns(ctx, request.InstrumentID)
	})
}

type portfolioTrendRequest struct {
	Range string `json:"range"`
}

type portfolioAllocationPage struct {
	Allocation portfolio.PortfolioDTO            `json:"allocation"`
	Calendar   application.WealthHistoryCalendar `json:"calendar"`
}

//export nestsaldo_investment_portfolio
func nestsaldo_investment_portfolio(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			ctx := context.Background()
			date, err := s.app.WealthHistoryCalendar(ctx)
			if err != nil {
				return nil, apierror.Wrap(err)
			}
			allocation, err := portfolio.NewService(s.app).Portfolio(ctx, account.AccountFilterRequest{})
			return portfolioAllocationPage{Allocation: allocation, Calendar: date}, err
		})
	})
}

//export nestsaldo_investment_portfolio_trend
func nestsaldo_investment_portfolio_trend(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return investmentRequest(handle, payload, out, func(s *managementSession, ctx context.Context, request portfolioTrendRequest) (any, error) {
		return portfolio.NewService(s.app).PortfolioTrend(ctx, request.Range)
	})
}
