#ifndef NESTWORTH_MAINTENANCE_H
#define NESTWORTH_MAINTENANCE_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Maintenance requires a ready management session. Only confirming a market
 * sync can start provider work. A snapshot confirmation applies one reviewed
 * chunk and allows stopping safely before the next chunk. */
int32_t nw_maintenance_health(uint64_t session, nw_buffer *response);
int32_t nw_market_catalog(uint64_t session, nw_buffer *response);
int32_t nw_market_detail(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_market_save_manual(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_market_set_source(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_market_sync_review(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_market_sync_confirm(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_market_sync_job(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_market_sync_cancel(uint64_t session, nw_text job_id, nw_buffer *response);
int32_t nw_snapshot_state(uint64_t session, nw_buffer *response);
int32_t nw_snapshot_review(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_snapshot_confirm(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_snapshot_discard(uint64_t session, nw_text plan_id, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
