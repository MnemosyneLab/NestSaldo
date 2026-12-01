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
int32_t nw_account_detail(uint64_t session, nw_text id, nw_buffer *response);
int32_t nw_account_options(uint64_t session, nw_buffer *response);
int32_t nw_account_create(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_account_update(uint64_t session, nw_text id, nw_text request, nw_buffer *response);
int32_t nw_account_set_archived(uint64_t session, nw_text id, uint8_t archived, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
