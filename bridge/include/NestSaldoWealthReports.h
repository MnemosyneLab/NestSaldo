#ifndef NESTSALDO_WEALTH_REPORTS_H
#define NESTSALDO_WEALTH_REPORTS_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Session-local automatic publications. Does not signal financial edits. */
int32_t nestsaldo_wealth_reports_revision(uint64_t session, nestsaldo_buffer *response);

/* Management sessions only. The list supplies opaque period IDs. Version 0
 * reads the latest immutable report. Generate requires an explicit preview
 * flag and may rebuild local snapshots. Only closed periods are published. */
int32_t nestsaldo_wealth_reports_list(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_wealth_report_read(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_wealth_report_compare(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_wealth_report_generate(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
