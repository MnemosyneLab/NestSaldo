#ifndef NESTSALDO_ACCOUNTS_H
#define NESTSALDO_ACCOUNTS_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Accounts require a ready management session. Requests are UTF-8 JSON
 * objects. Archive accepts 0 or 1 and succeeds with an empty response.
 * Successful reads and writes follow the nestsaldo_release buffer contract. */
int32_t nestsaldo_accounts_list(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
/* Groups and rows describe one valuation snapshot. Send a filter and optional
 * visibleIds in the request, or pass {} for all active accounts. This request
 * accepts up to 1 MiB to carry the UUIDs produced by localized search. */
int32_t nestsaldo_accounts_grouped(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_account_detail(uint64_t session, nestsaldo_text id, nestsaldo_buffer *response);
int32_t nestsaldo_account_cash_history(uint64_t session, nestsaldo_text id, nestsaldo_buffer *response);
/* The same newest-first history, with a positive maximum row count. */
int32_t nestsaldo_account_recent_cash_history(uint64_t session, nestsaldo_text id, int32_t limit, nestsaldo_buffer *response);
int32_t nestsaldo_account_options(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_account_preview_ownership(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_account_create(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_account_update(uint64_t session, nestsaldo_text id, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_account_set_archived(uint64_t session, nestsaldo_text id, uint8_t archived, nestsaldo_buffer *response);

/* Scoped Desktop reconciliation and product adapters. Each operation accepts one JSON request. */
int32_t nestsaldo_account_reconciliation(uint64_t session, nestsaldo_text operation, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_tasks_and_checks(uint64_t session, nestsaldo_text operation, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_account_products(uint64_t session, nestsaldo_text operation, nestsaldo_text request, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
