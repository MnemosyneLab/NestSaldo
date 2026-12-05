#ifndef NESTSALDO_INVESTMENT_H
#define NESTSALDO_INVESTMENT_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* These calls require a ready management session. Requests are UTF-8 JSON
 * objects. List/detail read local facts. Instrument metadata and quote-calendar
 * declarations use the desktop instrument and quote services. Position changes use the ledger preview contract. */
int32_t nestsaldo_investments_list(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_investment_detail(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_instrument_catalog(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_instrument_save(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_instrument_archive(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_instrument_closed_date(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_instrument_performance(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_instrument_performance_returns(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_investment_portfolio(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_investment_portfolio_trend(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
