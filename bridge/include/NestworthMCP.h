#ifndef NESTWORTH_MCP_H
#define NESTWORTH_MCP_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NW_MCP_DISABLE 0
#define NW_MCP_READ_ONLY 1
#define NW_MCP_READ_WRITE 2

#define NW_MCP_START_SERVICE 1
#define NW_MCP_STOP_SERVICE 2
#define NW_MCP_ISSUE_AUTHORIZATION 3
#define NW_MCP_REVOKE_AUTHORIZATION 4
#define NW_MCP_CHANGE_PERMISSION 5

/* Management sessions only. Status and recent receipts do not contain
 * credentials. Read configuration only for an explicit user reveal. */
int32_t nw_mcp_status(uint64_t session, nw_buffer *response);
int32_t nw_mcp_revision(uint64_t session, nw_buffer *response);
int32_t nw_mcp_recent(uint64_t session, nw_buffer *response);
int32_t nw_mcp_configure(uint64_t session, uint8_t access, nw_buffer *response);
/* Access is used for issuing authorization or changing permissions. */
int32_t nw_mcp_manage(uint64_t session, uint8_t action, uint8_t access, nw_buffer *response);
int32_t nw_mcp_connection(uint64_t session, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
