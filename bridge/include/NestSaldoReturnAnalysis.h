#ifndef NESTSALDO_RETURN_ANALYSIS_H
#define NESTSALDO_RETURN_ANALYSIS_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Return Analysis uses inclusive closed ledger-local dates. Projections may
 * fill the local derived daily-snapshot cache from retained facts. They never
 * change ledger facts or contact market data providers. */
int32_t nestsaldo_return_analysis_context(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_return_analysis_calendar_bounds(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_return_analysis_calendar(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_return_analysis_day(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_return_analysis_trend(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_return_analysis_contribution(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_return_analysis_contribution_item(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
