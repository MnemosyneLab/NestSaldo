#ifndef NESTSALDO_ASSET_CHANGES_H
#define NESTSALDO_ASSET_CHANGES_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Asset Changes uses inclusive closed ledger-local date ranges. Projection
 * calls may fill the local derived daily-snapshot cache. They never change
 * ledger facts or contact market data providers. */
int32_t nestsaldo_asset_changes_context(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_asset_changes_summary(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_asset_changes_driver(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_asset_changes_trend(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
/* Query plus day/week/month granularity. Returns closing allocations in ledger base currency. */
int32_t nestsaldo_asset_changes_structure(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_asset_changes_categories(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_asset_changes_category_detail(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
