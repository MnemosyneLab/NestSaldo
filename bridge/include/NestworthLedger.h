#ifndef NESTWORTH_LEDGER_H
#define NESTWORTH_LEDGER_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* These calls require a ready management session. List and preview accept
 * UTF-8 JSON objects. A preview plan belongs to the originating session;
 * confirmation accepts only the plan ID. Discard succeeds without a payload.
 * Response buffers follow the nw_release contract. */
int32_t nw_ledger_list(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_ledger_detail(uint64_t session, nw_text activity_id, nw_buffer *response);
int32_t nw_ledger_options(uint64_t session, nw_buffer *response);
/* Read-only current local quote and optional suggested missing draft side. */
int32_t nw_ledger_entry_quote(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_ledger_preview(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_ledger_confirm(uint64_t session, nw_text plan_id, nw_buffer *response);
int32_t nw_ledger_discard(uint64_t session, nw_text plan_id, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
