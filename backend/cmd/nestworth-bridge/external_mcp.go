package main

/*
#include "NestworthMCP.h"
*/
import "C"

import (
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/agent"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/mcpserver"
)

//export nw_mcp_status
func nw_mcp_status(handle C.uint64_t, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return agent.NewService(s.mcp).Status(), nil
		})
	})
}

//export nw_mcp_revision
func nw_mcp_revision(handle C.uint64_t, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return s.revision.Load(), nil
		})
	})
}

//export nw_mcp_recent
func nw_mcp_recent(handle C.uint64_t, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return agent.NewService(s.mcp).RecentOperations()
		})
	})
}

//export nw_mcp_configure
func nw_mcp_configure(handle C.uint64_t, access C.uint8_t, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			service := agent.NewService(s.mcp)
			switch access {
			case C.NW_MCP_DISABLE:
				return service.Disable()
			case C.NW_MCP_READ_ONLY:
				return service.Enable(mcpserver.ReadOnly)
			case C.NW_MCP_READ_WRITE:
				return service.Enable(mcpserver.ReadWrite)
			default:
				return nil, failure("validation", "access", "unsupported MCP permission")
			}
		})
	})
}

//export nw_mcp_manage
func nw_mcp_manage(handle C.uint64_t, action, access C.uint8_t, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			service := agent.NewService(s.mcp)
			switch action {
			case C.NW_MCP_START_SERVICE, C.NW_MCP_STOP_SERVICE:
				return service.SetEnabled(action == C.NW_MCP_START_SERVICE)
			case C.NW_MCP_REVOKE_AUTHORIZATION:
				return service.RevokeAuthorization()
			case C.NW_MCP_ISSUE_AUTHORIZATION, C.NW_MCP_CHANGE_PERMISSION:
				var mode string
				switch access {
				case C.NW_MCP_READ_ONLY:
					mode = mcpserver.ReadOnly
				case C.NW_MCP_READ_WRITE:
					mode = mcpserver.ReadWrite
				default:
					return nil, failure("validation", "access", "unsupported MCP permission")
				}
				if action == C.NW_MCP_ISSUE_AUTHORIZATION {
					return service.IssueAuthorization(mode)
				}
				return service.SetPermission(mode)
			default:
				return nil, failure("validation", "action", "unsupported MCP action")
			}
		})
	})
}

//export nw_mcp_connection
func nw_mcp_connection(handle C.uint64_t, out *C.nw_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			connection, err := agent.NewService(s.mcp).Connection()
			if err != nil {
				return nil, err
			}
			return connection.JSON, nil
		})
	})
}
