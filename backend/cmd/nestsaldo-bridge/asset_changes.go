package main

/*
#include "NestSaldoAssetChanges.h"
*/
import "C"

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analysis"
)

func analysisResponse[Response any](handle C.uint64_t, out *C.nestsaldo_buffer,
	operation func(*analysis.Service, context.Context) (Response, error)) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(session *managementSession) (any, error) {
			return operation(analysis.NewService(session.app), context.Background())
		})
	})
}

func analysisJSON[Request, Response any](handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer,
	operation func(*analysis.Service, context.Context, Request) (Response, error)) C.int32_t {
	return analysisResponse(handle, out, func(service *analysis.Service, ctx context.Context) (any, error) {
		var request Request
		if err := readJSONRequest(payload, &request); err != nil {
			return nil, err
		}
		return operation(service, ctx, request)
	})
}

//export nestsaldo_asset_changes_context
func nestsaldo_asset_changes_context(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return analysisResponse(handle, out, (*analysis.Service).AssetChangesContext)
}

//export nestsaldo_asset_changes_summary
func nestsaldo_asset_changes_summary(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeAssetChange)
}

//export nestsaldo_asset_changes_driver
func nestsaldo_asset_changes_driver(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeAssetDriverDetail)
}

//export nestsaldo_asset_changes_trend
func nestsaldo_asset_changes_trend(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeAssetTrend)
}

//export nestsaldo_asset_changes_structure
func nestsaldo_asset_changes_structure(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeAssetStructure)
}

//export nestsaldo_asset_changes_categories
func nestsaldo_asset_changes_categories(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeAssetCategories)
}

//export nestsaldo_asset_changes_category_detail
func nestsaldo_asset_changes_category_detail(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeAssetCategoryDetail)
}
