#ifndef NESTSALDO_BRIDGE_H
#define NESTSALDO_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define NESTSALDO_ABI_VERSION 1
#define NESTSALDO_OK 0
#define NESTSALDO_ERROR 1
#define NESTSALDO_NO_RESPONSE 2

typedef struct {
    const uint8_t *data;
    size_t length;
} nestsaldo_text;

typedef struct {
    uint8_t *data;
    size_t length;
} nestsaldo_buffer;

uint32_t nestsaldo_abi_version(void);
int32_t nestsaldo_open(uint32_t version, nestsaldo_text database_path, nestsaldo_text settings_path,
                uint64_t *session, nestsaldo_buffer *response);
/* Opens an existing native ledger for Directory and Settings. Close with nestsaldo_close. */
int32_t nestsaldo_open_management(uint32_t version, nestsaldo_text database_path, nestsaldo_text settings_path,
                           uint64_t *session, nestsaldo_buffer *response);
/* Reports a ready ledger or an empty setup session. The latter supports first
 * restore and creation. Close with nestsaldo_close. */
int32_t nestsaldo_open_startup(uint32_t version, nestsaldo_text database_path, nestsaldo_text settings_path,
                        nestsaldo_text system_timezone, uint64_t *session, nestsaldo_buffer *response);
/* Completes an empty setup session. Close and reopen after success. */
int32_t nestsaldo_complete_onboarding(uint64_t session, nestsaldo_text request, nestsaldo_buffer *response);
int32_t nestsaldo_overview(uint64_t session, nestsaldo_buffer *response);
/* Optional Overview upcoming-action summary from one local read. */
int32_t nestsaldo_overview_summaries(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_net_worth_trend(uint64_t session, nestsaldo_text range, nestsaldo_buffer *response);
int32_t nestsaldo_close(uint64_t session, nestsaldo_buffer *response);
void nestsaldo_release(nestsaldo_buffer *buffer);

#include "NestSaldoDirectory.h"
#include "NestSaldoAccounts.h"
#include "NestSaldoLedger.h"
#include "NestSaldoInvestment.h"
#include "NestSaldoMaintenance.h"
#include "NestSaldoWealthHistory.h"
#include "NestSaldoWealthReports.h"
#include "NestSaldoAssetChanges.h"
#include "NestSaldoReturnAnalysis.h"
#include "NestSaldoPreferences.h"
#include "NestSaldoMCP.h"
#include "NestSaldoLocalData.h"

#ifdef __cplusplus
}
#endif
#endif
