import Foundation

enum DirectoryKind: String, CaseIterable, Codable, Sendable {
    case member, institution, group

    fileprivate var bridgeValue: UInt8 {
        switch self {
        case .member: UInt8(NESTSALDO_DIRECTORY_MEMBER)
        case .institution: UInt8(NESTSALDO_DIRECTORY_INSTITUTION)
        case .group: UInt8(NESTSALDO_DIRECTORY_GROUP)
        }
    }
}

struct DirectoryEntry: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let name: String
    let iconKey: String
    let institutionType: String?
    let usesTypeIcon: Bool?
    private let archivedAt: String?

    var archived: Bool { archivedAt != nil }
    var automaticInstitutionIconType: String? { usesTypeIcon == true ? institutionType : nil }
}

struct DirectoryAccount: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let name: String
    let archived: Bool
}

struct DirectoryPageData: Decodable, Sendable {
    let entries: [DirectoryEntry]
    let institutionTypes: [String]
    let defaultIconsByType: [String: String]
    let icons: [String]

    func replacingEntry(_ replacement: DirectoryEntry) -> DirectoryPageData {
        DirectoryPageData(entries: entries.map { $0.id == replacement.id ? replacement : $0 },
                          institutionTypes: institutionTypes, defaultIconsByType: defaultIconsByType, icons: icons)
    }
}

struct DirectoryFailure: Error, Equatable {
    let code: String
    let field: String?
    let maxLength: Int?
}

enum DirectoryClient {
    static func list(paths: LedgerPaths, kind: DirectoryKind, includeArchived: Bool) async throws -> DirectoryPageData {
        try await call(paths) { session in
            try BridgeClient.read { nestsaldo_directory_list(session, kind.bridgeValue, includeArchived ? 1 : 0, $0) }
        }
    }

    static func accounts(paths: LedgerPaths, institutionID: String) async throws -> [DirectoryAccount] {
        try await call(paths) { session in
            try BridgeClient.withText(institutionID) { id in
                try BridgeClient.read { nestsaldo_directory_accounts(session, id, $0) }
            }
        }
    }

    static func create(paths: LedgerPaths, kind: DirectoryKind, name: String,
                       iconKey: String, institutionType: String? = nil) async throws -> DirectoryEntry {
        try await call(paths) { session in
            try BridgeClient.withText(name) { label in
                try BridgeClient.withText(iconKey) { icon in
                    try BridgeClient.withText(institutionType ?? "") { type in
                        try BridgeClient.read { nestsaldo_directory_create(session, kind.bridgeValue, label, icon, type, $0) }
                    }
                }
            }
        }
    }

    static func edit(paths: LedgerPaths, kind: DirectoryKind, id: String,
                     name: String, iconKey: String) async throws -> DirectoryEntry {
        try await call(paths) { session in
            try BridgeClient.withText(id) { key in
                try BridgeClient.withText(name) { label in
                    try BridgeClient.withText(iconKey) { icon in
                        try BridgeClient.read { nestsaldo_directory_edit(session, kind.bridgeValue, key, label, icon, $0) }
                    }
                }
            }
        }
    }

    static func setArchived(paths: LedgerPaths, kind: DirectoryKind, id: String, archived: Bool) async throws -> DirectoryEntry {
        try await call(paths) { session in
            try BridgeClient.withText(id) { key in
                try BridgeClient.read { nestsaldo_directory_set_archived(session, kind.bridgeValue, key, archived ? 1 : 0, $0) }
            }
        }
    }

    private static func call<T: Sendable>(_ paths: LedgerPaths,
        _ operation: @escaping @Sendable (UInt64) throws -> T) async throws -> T {
        do {
            return try await BridgeClient.withManagement(paths: paths, operation: operation)
        } catch let failure as LedgerFieldFailure {
            throw DirectoryFailure(code: failure.code, field: failure.field, maxLength: failure.maxLength)
        } catch LedgerFailure.backend(let code) {
            throw DirectoryFailure(code: code, field: nil, maxLength: nil)
        }
    }
}
