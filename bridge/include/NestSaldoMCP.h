#ifndef NESTSALDO_MCP_H
#define NESTSALDO_MCP_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NESTSALDO_MCP_DISABLE 0
#define NESTSALDO_MCP_READ_ONLY 1
#define NESTSALDO_MCP_READ_WRITE 2

#define NESTSALDO_MCP_START_SERVICE 1
#define NESTSALDO_MCP_STOP_SERVICE 2
#define NESTSALDO_MCP_ISSUE_AUTHORIZATION 3
#define NESTSALDO_MCP_REVOKE_AUTHORIZATION 4
#define NESTSALDO_MCP_CHANGE_PERMISSION 5

/* Management sessions only. Status and recent receipts do not contain
 * credentials. Read configuration only for an explicit user reveal. */
int32_t nestsaldo_mcp_status(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_mcp_revision(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_mcp_recent(uint64_t session, nestsaldo_buffer *response);
int32_t nestsaldo_mcp_configure(uint64_t session, uint8_t access, nestsaldo_buffer *response);
/* Access is used for issuing authorization or changing permissions. */
int32_t nestsaldo_mcp_manage(uint64_t session, uint8_t action, uint8_t access, nestsaldo_buffer *response);
int32_t nestsaldo_mcp_connection(uint64_t session, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
