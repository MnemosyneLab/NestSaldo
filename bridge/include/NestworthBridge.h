#ifndef NESTWORTH_BRIDGE_H
#define NESTWORTH_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define NW_ABI_VERSION 1
#define NW_OK 0
#define NW_ERROR 1
#define NW_NO_RESPONSE 2

typedef struct {
    const uint8_t *data;
    size_t length;
} nw_text;

typedef struct {
    uint8_t *data;
    size_t length;
} nw_buffer;

uint32_t nw_abi_version(void);
int32_t nw_open(uint32_t version, nw_text database_path, nw_text settings_path,
                uint64_t *session, nw_buffer *response);
/* Opens an existing native ledger for Directory and Settings. Close with nw_close. */
int32_t nw_open_management(uint32_t version, nw_text database_path, nw_text settings_path,
                           uint64_t *session, nw_buffer *response);
/* Reports a ready ledger or an empty setup session. The latter supports first
 * restore and creation. Close with nw_close. */
int32_t nw_open_startup(uint32_t version, nw_text database_path, nw_text settings_path,
                        nw_text system_timezone, uint64_t *session, nw_buffer *response);
/* Completes an empty setup session. Close and reopen after success. */
int32_t nw_complete_onboarding(uint64_t session, nw_text request, nw_buffer *response);
int32_t nw_overview(uint64_t session, nw_buffer *response);
/* Optional Overview liquidity and upcoming-action summaries from one local read. */
int32_t nw_overview_summaries(uint64_t session, nw_buffer *response);
int32_t nw_net_worth_trend(uint64_t session, nw_text range, nw_buffer *response);
int32_t nw_close(uint64_t session, nw_buffer *response);
void nw_release(nw_buffer *buffer);

#include "NestworthDirectory.h"
#include "NestworthAccounts.h"
#include "NestworthLedger.h"
#include "NestworthInvestment.h"
#include "NestworthMaintenance.h"
#include "NestworthWealthHistory.h"
#include "NestworthAssetChanges.h"
#include "NestworthReturnAnalysis.h"
#include "NestworthPreferences.h"
#include "NestworthMCP.h"
#include "NestworthLocalData.h"

#ifdef __cplusplus
}
#endif
#endif
