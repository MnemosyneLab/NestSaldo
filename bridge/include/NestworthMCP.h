#ifndef NESTWORTH_MCP_H
#define NESTWORTH_MCP_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NW_MCP_DISABLE 0
#define NW_MCP_READ_ONLY 1
#define NW_MCP_READ_WRITE 2

/* Management sessions only. Status and recent receipts do not contain
 * credentials. Read configuration only for an explicit user reveal. */
int32_t nw_mcp_status(uint64_t session, nw_buffer *response);
int32_t nw_mcp_revision(uint64_t session, nw_buffer *response);
int32_t nw_mcp_recent(uint64_t session, nw_buffer *response);
int32_t nw_mcp_configure(uint64_t session, uint8_t access, nw_buffer *response);
int32_t nw_mcp_connection(uint64_t session, nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
