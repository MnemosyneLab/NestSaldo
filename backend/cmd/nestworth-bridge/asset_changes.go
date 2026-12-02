package main

/*
#include "NestworthAssetChanges.h"
*/
import "C"

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/analysis"
)

func assetChangesResponse[Response any](handle C.uint64_t, out *C.nw_buffer,
	operation func(*analysis.Service, context.Context) (Response, error)) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(session *managementSession) (any, error) {
			return operation(analysis.NewService(session.app), context.Background())
		})
	})
}

func assetChangesJSON[Request, Response any](handle C.uint64_t, payload C.nw_text, out *C.nw_buffer,
	operation func(*analysis.Service, context.Context, Request) (Response, error)) C.int32_t {
	return assetChangesResponse(handle, out, func(service *analysis.Service, ctx context.Context) (any, error) {
		var request Request
		if err := readJSONRequest(payload, &request); err != nil {
			return nil, err
		}
		return operation(service, ctx, request)
	})
}

//export nw_asset_changes_context
func nw_asset_changes_context(handle C.uint64_t, out *C.nw_buffer) C.int32_t {
	return assetChangesResponse(handle, out, (*analysis.Service).AssetChangesContext)
}

//export nw_asset_changes_summary
func nw_asset_changes_summary(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return assetChangesJSON(handle, payload, out, (*analysis.Service).NativeAssetChange)
}

//export nw_asset_changes_driver
func nw_asset_changes_driver(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return assetChangesJSON(handle, payload, out, (*analysis.Service).NativeAssetDriverDetail)
}

//export nw_asset_changes_trend
func nw_asset_changes_trend(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return assetChangesJSON(handle, payload, out, (*analysis.Service).NativeAssetTrend)
}

//export nw_asset_changes_categories
func nw_asset_changes_categories(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return assetChangesJSON(handle, payload, out, (*analysis.Service).NativeAssetCategories)
}

//export nw_asset_changes_category_detail
func nw_asset_changes_category_detail(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return assetChangesJSON(handle, payload, out, (*analysis.Service).NativeAssetCategoryDetail)
}
