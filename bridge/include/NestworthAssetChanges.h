#ifndef NESTWORTH_ASSET_CHANGES_H
#define NESTWORTH_ASSET_CHANGES_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Asset Changes uses inclusive closed ledger-local date ranges. Projection
 * calls may fill the local derived daily-snapshot cache. They never change
 * ledger facts or contact market data providers. */
int32_t nw_asset_changes_context(uint64_t session, nw_buffer *response);
int32_t nw_asset_changes_summary(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_asset_changes_driver(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_asset_changes_trend(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_asset_changes_categories(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_asset_changes_category_detail(uint64_t session, nw_text request, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
