#ifndef NESTWORTH_ACCOUNTS_H
#define NESTWORTH_ACCOUNTS_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Accounts require a ready management session. Requests are UTF-8 JSON
 * objects. Archive accepts 0 or 1 and succeeds with an empty response.
 * Successful reads and writes follow the nw_release buffer contract. */
int32_t nw_accounts_list(uint64_t session, nw_text request, nw_buffer *response);
/* Groups and rows describe one valuation snapshot. Send a filter and optional
 * visibleIds in the request, or pass {} for all active accounts. */
int32_t nw_accounts_grouped(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_account_detail(uint64_t session, nw_text id, nw_buffer *response);
int32_t nw_account_cash_history(uint64_t session, nw_text id, nw_buffer *response);
int32_t nw_account_options(uint64_t session, nw_buffer *response);
int32_t nw_account_create(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_account_update(uint64_t session, nw_text id, nw_text request, nw_buffer *response);
int32_t nw_account_set_archived(uint64_t session, nw_text id, uint8_t archived, nw_buffer *response);

/* Scoped Desktop reconciliation and product adapters. Each operation accepts one JSON request. */
int32_t nw_account_reconciliation(uint64_t session, nw_text operation, nw_text request, nw_buffer *response);
int32_t nw_tasks_and_checks(uint64_t session, nw_text operation, nw_text request, nw_buffer *response);
int32_t nw_account_products(uint64_t session, nw_text operation, nw_text request, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
