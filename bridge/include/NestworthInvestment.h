#ifndef NESTWORTH_INVESTMENT_H
#define NESTWORTH_INVESTMENT_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* These calls require a ready management session. Requests are UTF-8 JSON
 * objects. List/detail read local facts. Instrument metadata and quote-calendar
 * declarations use the desktop instrument and quote services. Position changes use the ledger preview contract. */
int32_t nw_investments_list(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_investment_detail(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_instrument_catalog(uint64_t session, nw_buffer *response);
int32_t nw_instrument_save(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_instrument_archive(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_instrument_closed_date(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_instrument_performance(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_instrument_performance_returns(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_investment_portfolio(uint64_t session, nw_buffer *response);
int32_t nw_investment_portfolio_trend(uint64_t session, nw_text request, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
