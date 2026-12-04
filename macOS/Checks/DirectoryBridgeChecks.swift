import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}

@main
enum DirectoryBridgeChecks {
    static func main() async throws {
        guard CommandLine.arguments.count == 2,
              let paths = LedgerPaths(environment: ProcessInfo.processInfo.environment) else {
            throw CheckFailure("Run with scripts/tests/test-native-directory to generate isolated fixtures")
        }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "mutate": try await mutate(paths)
        case "reopen": try await reopen(paths)
        case "empty":
            for kind in DirectoryKind.allCases {
                let page = try await DirectoryClient.list(paths: paths, kind: kind, includeArchived: true)
                try require(page.entries.isEmpty, "empty fixture returned directory entries")
            }
            print("Empty synthetic ledger: all categories returned empty lists.")
        default: throw CheckFailure("Unknown check")
        }
    }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw CheckFailure(message) }
    }

    private static func expectFailure(_ expected: DirectoryFailure,
                                      _ operation: () async throws -> DirectoryEntry) async throws {
        do {
            _ = try await operation()
        } catch let error as DirectoryFailure {
            try require(error == expected, "expected \(expected), received \(error)")
            return
        }
        throw CheckFailure("unexpectedly accepted operation requiring \(expected)")
    }

    private static func mutate(_ paths: LedgerPaths) async throws {
        for kind in DirectoryKind.allCases {
            let type = kind == .institution ? "employer" : nil
            let created = try await DirectoryClient.create(paths: paths, kind: kind, name: "  Check  ", iconKey: "", institutionType: type)
            let defaultIcon = switch kind { case .institution: "building"; case .member: "user"; case .group: "folder" }
            try require(created.name == "Check" && created.iconKey == defaultIcon && created.institutionType == type, "default icon, trimmed name or type")
            let renamed = try await DirectoryClient.edit(paths: paths, kind: kind, id: created.id, name: "検証", iconKey: "goal")
            try require(renamed.name == "検証" && renamed.iconKey == "goal", "combined edit")
            try await expectFailure(DirectoryFailure(code: "validation", field: "iconKey", maxLength: nil)) {
                try await DirectoryClient.edit(paths: paths, kind: kind, id: created.id, name: "partial write", iconKey: "unknown")
            }
            let archived = try await DirectoryClient.setArchived(paths: paths, kind: kind, id: created.id, archived: true)
            try require(archived.archived && archived.name == renamed.name && archived.iconKey == renamed.iconKey, "atomic failure or archive")
            let active = try await DirectoryClient.list(paths: paths, kind: kind, includeArchived: false)
            try require(!active.entries.contains { $0.id == archived.id }, "archived entry in active list")
            let all = try await DirectoryClient.list(paths: paths, kind: kind, includeArchived: true)
            try require(all.entries.contains(archived), "archived entry missing")
            try require(Set(all.icons).count == all.icons.count && all.icons.contains("goal"), "invalid icon catalog")
            try require(all.icons.contains("bank-logo:icbc") == (kind == .institution), "bank artwork category")
            try require(all.institutionTypes.count == 7 && all.defaultIconsByType["employer"] == "building", "type catalog")
            _ = try await DirectoryClient.setArchived(paths: paths, kind: kind, id: created.id, archived: false)
            print("\(kind.rawValue): create, edit, atomic rejection, archive, filters and restore passed.")
        }

        try await expectFailure(DirectoryFailure(code: "validation", field: "name", maxLength: 120)) {
            try await DirectoryClient.create(paths: paths, kind: .group, name: String(repeating: "所", count: 121), iconKey: "")
        }
        try await expectFailure(DirectoryFailure(code: "validation", field: "name", maxLength: nil)) {
            try await DirectoryClient.create(paths: paths, kind: .group, name: "  ", iconKey: "")
        }
        try await expectFailure(DirectoryFailure(code: "validation", field: "institutionType", maxLength: nil)) {
            try await DirectoryClient.create(paths: paths, kind: .institution, name: "Bad type", iconKey: "", institutionType: "invalid")
        }

        let members = try await DirectoryClient.list(paths: paths, kind: .member, includeArchived: false)
        guard let owner = members.entries.first(where: { $0.name == "Synthetic owner" }) else { throw CheckFailure("expected fixture owner") }
        try await expectFailure(DirectoryFailure(code: "conflict", field: "memberId", maxLength: nil)) {
            try await DirectoryClient.setArchived(paths: paths, kind: .member, id: owner.id, archived: true)
        }

        let automatic = try await DirectoryClient.create(paths: paths, kind: .institution, name: "Automatic Type",
                                                         iconKey: "", institutionType: "bank")
        try require(automatic.iconKey == "bank" && automatic.automaticInstitutionIconType == "bank", "automatic bank artwork")
        let renamed = try await DirectoryClient.edit(paths: paths, kind: .institution, id: automatic.id,
                                                      name: "Renamed Automatic Type", iconKey: "")
        try require(renamed.automaticInstitutionIconType == "bank", "name edit pinned the automatic artwork")
        let explicit = try await DirectoryClient.create(paths: paths, kind: .institution, name: "Explicit Same Key",
                                                        iconKey: "bank", institutionType: "bank")
        try require(explicit.iconKey == automatic.iconKey && explicit.automaticInstitutionIconType == nil, "explicit legacy key lost")
        let logo = try await DirectoryClient.create(paths: paths, kind: .institution, name: "Known Logo",
                                                    iconKey: "bank-logo:icbc", institutionType: "bank")
        try require(logo.iconKey == "bank-logo:icbc" && logo.automaticInstitutionIconType == nil, "bank logo lost")

        let institutions = try await DirectoryClient.list(paths: paths, kind: .institution, includeArchived: false)
        guard let broker = institutions.entries.first(where: { $0.name == "Broker A" }),
              let bank = institutions.entries.first(where: { $0.name == "Bank B" }) else { throw CheckFailure("expected synthetic institutions") }
        let brokerAccounts = try await DirectoryClient.accounts(paths: paths, institutionID: broker.id)
        let bankAccounts = try await DirectoryClient.accounts(paths: paths, institutionID: bank.id)
        try require(brokerAccounts.map(\.name) == ["Savings"] && bankAccounts.map(\.name) == ["Savings"], "institution filter")
        try require(brokerAccounts[0].id != bankAccounts[0].id, "merged distinct accounts with the same name")
        _ = try await DirectoryClient.setArchived(paths: paths, kind: .institution, id: bank.id, archived: true)
        let afterArchive = try await DirectoryClient.accounts(paths: paths, institutionID: bank.id)
        try require(afterArchive == bankAccounts, "account link lost after institution archive")
        print("Validation, active-owner protection, institution accounts and archived references passed.")
    }

    private static func reopen(_ paths: LedgerPaths) async throws {
        for kind in DirectoryKind.allCases {
            let page = try await DirectoryClient.list(paths: paths, kind: kind, includeArchived: false)
            let rows = page.entries.filter { $0.name == "検証" && $0.iconKey == "goal" }
            try require(rows.count == 1 && !rows[0].archived, "lost edit after process restart")
        }
        let members = try await DirectoryClient.list(paths: paths, kind: .member, includeArchived: false)
        try require(members.entries.contains { $0.name == "Synthetic owner" }, "owner was archived")
        let all = try await DirectoryClient.list(paths: paths, kind: .institution, includeArchived: true)
        guard let bank = all.entries.first(where: { $0.name == "Bank B" }) else { throw CheckFailure("lost archived bank") }
        let expected = [("Renamed Automatic Type", "bank", "bank"),
                        ("Explicit Same Key", "bank", nil), ("Known Logo", "bank-logo:icbc", nil)]
        for (name, key, automaticType) in expected {
            guard let entry = all.entries.first(where: { $0.name == name }) else {
                throw CheckFailure("missing persisted institution: " + name)
            }
            try require(entry.iconKey == key && entry.automaticInstitutionIconType == automaticType, "persisted artwork changed: " + name)
        }
        let accounts = try await DirectoryClient.accounts(paths: paths, institutionID: bank.id)
        try require(bank.archived && accounts.map(\.name) == ["Savings"], "lost archived institution reference")
        print("Fresh process: all three changes, owner guard and archived institution account link persisted.")
    }
}
