#ifndef NESTSALDO_LEDGER_H
#define NESTSALDO_LEDGER_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* These calls require a ready management session. List and preview accept
 * UTF-8 JSON objects. A preview plan belongs to the originating session;
 * confirmation accepts only the plan ID. Discard succeeds without a payload.
 * Response buffers follow the nestsaldo_release contract. */
int32_t nestsaldo_ledger_list(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_ledger_detail(uint64_t session, nestsaldo_text activity_id, nestsaldo_buffer *response);
int32_t nestsaldo_ledger_options(uint64_t session, nestsaldo_buffer *response);
/* Read-only current local quote and optional suggested missing draft side. */
int32_t nestsaldo_ledger_entry_quote(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
/* JSON preview review endpoints use signed account balances. Resulting values
 * retain the debt basis for liabilities: negative credit-card debt is an
 * overpayment. card_overpayment_return uses debtAccountId, cashAccountId,
 * principal/principalCurrency, and optional fee/feeCurrency. Its stored
 * activity is debt_draw with an internal_transfer debt leg. */
int32_t nestsaldo_ledger_preview(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_ledger_confirm(uint64_t session, nestsaldo_text plan_id, nestsaldo_buffer *response);
int32_t nestsaldo_ledger_discard(uint64_t session, nestsaldo_text plan_id, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
