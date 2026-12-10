#ifndef NESTSALDO_MAINTENANCE_H
#define NESTSALDO_MAINTENANCE_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Maintenance requires a ready management session. Only confirming a market
 * sync can start provider work. A snapshot confirmation applies one reviewed
 * chunk and allows stopping safely before the next chunk. */
int32_t nestsaldo_maintenance_health(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_market_catalog(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_market_detail(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_market_save_manual(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_market_set_source(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_market_sync_review(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_market_sync_confirm(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
/* Optional progressOnly returns a compact progress object instead of the full
 * job. In either mode jobId selects an exact job and omission selects current. */
int32_t nestsaldo_market_sync_job(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_market_sync_cancel(uint64_t session, nestsaldo_text job_id, nestsaldo_buffer *response);
int32_t nestsaldo_snapshot_state(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_snapshot_review(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_snapshot_confirm(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_snapshot_discard(uint64_t session, nestsaldo_text plan_id, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
