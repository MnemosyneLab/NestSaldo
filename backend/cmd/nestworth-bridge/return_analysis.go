package main

/*
#include "NestworthReturnAnalysis.h"
*/
import "C"

import "github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/analysis"

//export nw_return_analysis_context
func nw_return_analysis_context(handle C.uint64_t, out *C.nw_buffer) C.int32_t {
	return analysisResponse(handle, out, (*analysis.Service).NativeReturnContext)
}

//export nw_return_analysis_calendar_bounds
func nw_return_analysis_calendar_bounds(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeReturnCalendarBounds)
}

//export nw_return_analysis_calendar
func nw_return_analysis_calendar(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeReturnCalendar)
}

//export nw_return_analysis_day
func nw_return_analysis_day(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeReturnDay)
}

//export nw_return_analysis_trend
func nw_return_analysis_trend(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeReturnTrend)
}

//export nw_return_analysis_contribution
func nw_return_analysis_contribution(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeContribution)
}

//export nw_return_analysis_contribution_item
func nw_return_analysis_contribution_item(handle C.uint64_t, payload C.nw_text, out *C.nw_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeContributionItem)
}
