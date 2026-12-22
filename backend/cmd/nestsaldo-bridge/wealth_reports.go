package main

/*
#include "NestSaldoWealthReports.h"
*/
import "C"

import "github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/analysis"

//export nestsaldo_wealth_reports_revision
func nestsaldo_wealth_reports_revision(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(m *managementSession) (any, error) {
			return m.reportRevision.Load(), nil
		})
	})
}

//export nestsaldo_wealth_reports_list
func nestsaldo_wealth_reports_list(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).ListWealthReports)
}

//export nestsaldo_wealth_report_read
func nestsaldo_wealth_report_read(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).ReadWealthReport)
}

//export nestsaldo_wealth_report_generate
func nestsaldo_wealth_report_generate(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).GenerateWealthReport)
}

//export nestsaldo_wealth_report_compare
func nestsaldo_wealth_report_compare(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return analysisJSON(handle, payload, out, (*analysis.Service).CompareWealthReports)
}
