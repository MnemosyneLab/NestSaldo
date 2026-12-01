#ifndef NESTWORTH_INVESTMENT_H
#define NESTWORTH_INVESTMENT_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* These calls require a ready management session. Requests are UTF-8 JSON
 * objects. List/detail read local facts; the mutation creates a manually
 * priced instrument. Position changes use the ledger preview contract. */
int32_t nw_investments_list(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_investment_detail(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_investment_create_instrument(uint64_t session, nw_text request, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
