#ifndef NESTWORTH_WEALTH_HISTORY_H
#define NESTWORTH_WEALTH_HISTORY_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* These read-only calls require a ready management session. Date arguments
 * are ledger-local YYYY-MM-DD labels. Overview accepts a "current" comparison;
 * series contains only closed days and supports up to 31 inclusive dates. */
int32_t nw_wealth_history_context(uint64_t session, nw_buffer *response);
int32_t nw_wealth_history_current(uint64_t session, nw_buffer *response);
int32_t nw_wealth_history_overview(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_wealth_history_series(uint64_t session, nw_text request, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
