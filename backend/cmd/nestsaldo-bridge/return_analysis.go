package main

/*
#include "NestSaldoReturnAnalysis.h"
*/
import "C"

import "github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analysis"

//export nestsaldo_return_analysis_context
func nestsaldo_return_analysis_context(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return analysisResponse(handle, out, (*analysis.Service).NativeReturnContext)
}

//export nestsaldo_return_analysis_calendar_bounds
func nestsaldo_return_analysis_calendar_bounds(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeReturnCalendarBounds)
}

//export nestsaldo_return_analysis_calendar
func nestsaldo_return_analysis_calendar(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeReturnCalendar)
}

//export nestsaldo_return_analysis_day
func nestsaldo_return_analysis_day(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeReturnDay)
}

//export nestsaldo_return_analysis_trend
func nestsaldo_return_analysis_trend(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeReturnTrend)
}

//export nestsaldo_return_analysis_contribution
func nestsaldo_return_analysis_contribution(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeContribution)
}

//export nestsaldo_return_analysis_contribution_item
func nestsaldo_return_analysis_contribution_item(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).NativeContributionItem)
}
