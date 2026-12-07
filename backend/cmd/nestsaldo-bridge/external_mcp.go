package main

/*
#include "NestSaldoMCP.h"
*/
import "C"

import (
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/agent"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/mcpserver"
)

//export nestsaldo_mcp_status
func nestsaldo_mcp_status(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return agent.NewService(s.mcp).Status(), nil
		})
	})
}

//export nestsaldo_mcp_revision
func nestsaldo_mcp_revision(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return s.revision.Load(), nil
		})
	})
}

//export nestsaldo_mcp_recent
func nestsaldo_mcp_recent(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return agent.NewService(s.mcp).RecentOperations()
		})
	})
}

//export nestsaldo_mcp_configure
func nestsaldo_mcp_configure(handle C.uint64_t, access C.uint8_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			service := agent.NewService(s.mcp)
			switch access {
			case C.NESTSALDO_MCP_DISABLE:
				return service.Disable()
			case C.NESTSALDO_MCP_READ_ONLY:
				return service.Enable(mcpserver.ReadOnly)
			case C.NESTSALDO_MCP_READ_WRITE:
				return service.Enable(mcpserver.ReadWrite)
			default:
				return nil, failure("validation", "access", "unsupported MCP permission")
			}
		})
	})
}

//export nestsaldo_mcp_manage
func nestsaldo_mcp_manage(handle C.uint64_t, action, access C.uint8_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			service := agent.NewService(s.mcp)
			switch action {
			case C.NESTSALDO_MCP_START_SERVICE, C.NESTSALDO_MCP_STOP_SERVICE:
				return service.SetEnabled(action == C.NESTSALDO_MCP_START_SERVICE)
			case C.NESTSALDO_MCP_REVOKE_AUTHORIZATION:
				return service.RevokeAuthorization()
			case C.NESTSALDO_MCP_ISSUE_AUTHORIZATION, C.NESTSALDO_MCP_CHANGE_PERMISSION:
				var mode string
				switch access {
				case C.NESTSALDO_MCP_READ_ONLY:
					mode = mcpserver.ReadOnly
				case C.NESTSALDO_MCP_READ_WRITE:
					mode = mcpserver.ReadWrite
				default:
					return nil, failure("validation", "access", "unsupported MCP permission")
				}
				if action == C.NESTSALDO_MCP_ISSUE_AUTHORIZATION {
					return service.IssueAuthorization(mode)
				}
				return service.SetPermission(mode)
			default:
				return nil, failure("validation", "action", "unsupported MCP action")
			}
		})
	})
}

//export nestsaldo_mcp_connection
func nestsaldo_mcp_connection(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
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
