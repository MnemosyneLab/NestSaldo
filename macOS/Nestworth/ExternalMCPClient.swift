import Foundation

enum ExternalMCPAccess: String, CaseIterable, Decodable {
    case readOnly = "read_only"
    case readWrite = "read_write"
}

struct ExternalMCPStatus: Decodable {
    let running: Bool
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
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.read { nw_mcp_status(session, $0) }
        }
    }

    static func revision(_ paths: LedgerPaths) async throws -> UInt64 {
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.read { nw_mcp_revision(session, $0) }
        }
    }

    static func recent(_ paths: LedgerPaths) async throws -> [ExternalMCPOperation] {
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.read { nw_mcp_recent(session, $0) }
        }
    }

    static func configure(_ paths: LedgerPaths, access: ExternalMCPAccess?) async throws -> ExternalMCPStatus {
        let value: UInt8 = switch access {
        case .readOnly: UInt8(NW_MCP_READ_ONLY)
        case .readWrite: UInt8(NW_MCP_READ_WRITE)
        case nil: UInt8(NW_MCP_DISABLE)
        }
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.read { nw_mcp_configure(session, value, $0) }
        }
    }

    static func connection(_ paths: LedgerPaths) async throws -> String {
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.read { nw_mcp_connection(session, $0) }
        }
    }
}
