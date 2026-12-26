import Foundation

enum ExternalMCPAccess: String, CaseIterable, Decodable {
    case readOnly = "read_only"
    case readWrite = "read_write"
}

struct ExternalMCPStatus: Decodable {
    let enabled, running, authorized, configurationAvailable: Bool
    let mode: ExternalMCPAccess
    let endpoint: String
    let instanceId: String
    let error: String?
}

struct ExternalMCPOperation: Decodable, Identifiable {
    let id: String
    let tool: String
    let status: String
    let createdAt: String
}

enum ExternalMCPClient {
    static func status(_ paths: LedgerPaths) async throws -> ExternalMCPStatus {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.read { nestsaldo_mcp_status(session, $0) }
        }
    }

    static func revision(_ paths: LedgerPaths) async throws -> UInt64 {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.read { nestsaldo_mcp_revision(session, $0) }
        }
    }

    static func recent(_ paths: LedgerPaths) async throws -> [ExternalMCPOperation] {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.read { nestsaldo_mcp_recent(session, $0) }
        }
    }

    enum Change: Sendable {
        case service(Bool)
        case issue(ExternalMCPAccess)
        case revoke
        case permission(ExternalMCPAccess)
    }

    static func manage(_ paths: LedgerPaths, _ change: Change) async throws -> ExternalMCPStatus {
        let (action, access): (Int32, ExternalMCPAccess?) = switch change {
        case .service(let enabled): (enabled ? NESTSALDO_MCP_START_SERVICE : NESTSALDO_MCP_STOP_SERVICE, nil)
        case .issue(let access): (NESTSALDO_MCP_ISSUE_AUTHORIZATION, access)
        case .revoke: (NESTSALDO_MCP_REVOKE_AUTHORIZATION, nil)
        case .permission(let access): (NESTSALDO_MCP_CHANGE_PERMISSION, access)
        }
        let permission: Int32 = switch access {
        case .readOnly: NESTSALDO_MCP_READ_ONLY
        case .readWrite: NESTSALDO_MCP_READ_WRITE
        case nil: 0
        }
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.read { nestsaldo_mcp_manage(session, UInt8(action), UInt8(permission), $0) }
        }
    }

    static func connection(_ paths: LedgerPaths) async throws -> String {
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.read { nestsaldo_mcp_connection(session, $0) }
        }
    }
}
