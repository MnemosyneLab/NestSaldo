import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
enum ExternalMCPBridgeChecks {
    static func main() async throws {
        guard CommandLine.arguments.count == 2, let paths = LedgerPaths(environment: ProcessInfo.processInfo.environment) else {
            throw CheckFailure("Run scripts/tests/test-native-external-mcp with a fresh synthetic ledger")
        }
        let database = URL(filePath: paths.database).standardizedFileURL
        let preferences = URL(filePath: paths.settings).standardizedFileURL
        guard database.lastPathComponent == "ledger.sqlite3",
              preferences == database.deletingLastPathComponent().appending(path: "preferences.json"),
              FileManager.default.fileExists(atPath: preferences.path()) else { throw CheckFailure("Missing synthetic preferences") }
        let validation = Process()
        validation.executableURL = URL(filePath: "/usr/bin/sqlite3")
        // The test owns this fixture, and each prior phase has exited and checkpointed its WAL.
        let readOnlyURI = database.appending(queryItems: [URLQueryItem(name: "immutable", value: "1")])
        validation.arguments = ["-readonly", readOnlyURI.absoluteString, """
            SELECT count(*) FROM households WHERE name='Synthetic native overview QA'
            AND EXISTS(SELECT 1 FROM app_configuration WHERE key='qa.native_overview');
            """]
        let output = Pipe()
        validation.standardOutput = output
        try validation.run()
        validation.waitUntilExit()
        guard validation.terminationStatus == 0, output.fileHandleForReading.readDataToEndOfFile() == Data("1\n".utf8)
        else { throw CheckFailure("Missing synthetic fixture marker") }

        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "enable":
            let initial = try await ExternalMCPClient.status(paths)
            try require(!initial.enabled && !initial.running && !initial.authorized && initial.mode == .readOnly, "new fixture must start with MCP off")
            try await requireDisabledConnection(paths)
            let empty = try await ExternalMCPClient.recent(paths)
            try require(empty.isEmpty, "fresh fixture contained external operations")
            let grant = try await ExternalMCPClient.manage(paths, .issue(.readOnly))
            try require(grant.authorized && !grant.enabled && !grant.running && !grant.configurationAvailable,
                        "issuing read-only authorization must not start the server")
            let status = try await ExternalMCPClient.manage(paths, .service(true))
            try require(status.running && status.authorized && status.configurationAvailable && status.mode == .readOnly,
                        "start with the previously created authorization")
            try await assertRunning(paths, status: status)
            print("Enabled read-only MCP through the Swift/C/Go bridge. Connection authenticated; receipts were empty.")
        case "change":
            let resumed = try await ExternalMCPClient.status(paths)
            try require(resumed.running && resumed.mode == .readOnly, "read-only preference failed to resume")
            let previous = try await connection(paths)
            let changed = try await ExternalMCPClient.manage(paths, .permission(.readWrite))
            try require(changed.running && changed.mode == .readWrite && changed.instanceId == resumed.instanceId,
                        "permission change lost the instance or mode")
            let updated = try await connection(paths)
            try require(updated.url == previous.url && updated.headers == previous.headers,
                        "permission change altered existing client configuration")
            try require(try await initialize(previous) == 200, "existing credential lost access")
            try await assertRunning(paths, status: changed)
            let initialRevision = try await ExternalMCPClient.revision(paths)
            let operationID = UUID().uuidString.lowercased()
            let (reply, code) = try await send(updated, body: """
                {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"create_group","arguments":{"operationId":"\(operationID)","input":{"name":"Synthetic external MCP group"}}}}
                """)
            try require(code == 200, "synthetic client write failed")
            let envelope = try JSONSerialization.jsonObject(with: reply) as? [String: Any]
            let result = envelope?["result"] as? [String: Any]
            try require(result != nil && result?["isError"] as? Bool != true, "external client write returned an MCP error")
            let revision = try await ExternalMCPClient.revision(paths)
            try require(revision == initialRevision + 1, "external write did not advance the ledger revision")
            let receipts = try await ExternalMCPClient.recent(paths)
            try require(receipts.count == 1 && receipts[0].id == operationID && receipts[0].tool == "create_group"
                        && receipts[0].status == "succeeded", "missing successful client write receipt")
            print("Fresh process resumed read-only MCP. Changing to read/write preserved the endpoint and token; a synthetic write produced its activity receipt.")
        case "disable":
            let before = try await ExternalMCPClient.status(paths)
            try require(before.running && before.mode == .readWrite, "read/write permission failed to resume")
            let receipts = try await ExternalMCPClient.recent(paths)
            try require(receipts.count == 1 && receipts[0].tool == "create_group", "receipt did not survive restart")
            let previous = try await connection(paths)
            let stopped = try await ExternalMCPClient.manage(paths, .service(false))
            try require(!stopped.enabled && !stopped.running && stopped.authorized && stopped.configurationAvailable,
                        "stopping must retain authorization")
            let retained = try await connection(paths)
            try require(retained.url == previous.url && retained.headers == previous.headers,
                        "stopping changed connection configuration")
            print("Stopping the service retained its endpoint and token.")
        case "off":
            let state = try await ExternalMCPClient.status(paths)
            try require(!state.enabled && !state.running && state.authorized && state.mode == .readWrite,
                        "the offline authorization did not survive a restart")
            let previous = try await connection(paths)
            let running = try await ExternalMCPClient.manage(paths, .service(true))
            let oldCode = try await initialize(previous)
            try require(running.endpoint == previous.url.absoluteString && oldCode == 200,
                        "existing credentials did not reconnect")
            let rotated = try await ExternalMCPClient.manage(paths, .issue(.readWrite))
            let current = try await connection(paths)
            try require(rotated.running && previous.url == current.url && previous.headers != current.headers,
                        "rotation changed the endpoint or failed to replace the token")
            try require(try await initialize(previous) == 401, "previous token retained access")
            try require(try await initialize(current) == 200, "new token could not connect")
            let revoked = try await ExternalMCPClient.manage(paths, .revoke)
            try require(revoked.running && revoked.enabled && !revoked.authorized && !revoked.configurationAvailable,
                        "revocation stopped the service or kept credentials")
            try require(try await initialize(current) == 401, "revoked token retained access")
            try await requireDisabledConnection(paths)
            _ = try await ExternalMCPClient.manage(paths, .service(false))
            print("Fresh process retained offline authorization. Restart reused the configuration, and rotate/revoke took effect on the active listener.")
        default: throw CheckFailure("Unknown test phase")
        }
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckFailure(message) }
    }

    private struct Endpoint: Decodable { let url: URL; let headers: [String: String] }
    private struct Configuration: Decodable { let mcpServers: [String: Endpoint] }

    private static func connection(_ paths: LedgerPaths) async throws -> Endpoint {
        let json = try await ExternalMCPClient.connection(paths)
        let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
        guard let endpoint = config.mcpServers["nestsaldo"], endpoint.url.scheme == "http",
              endpoint.url.host == "127.0.0.1", endpoint.url.path == "/mcp",
              endpoint.headers["Authorization"]?.hasPrefix("Bearer ") == true
        else { throw CheckFailure("Invalid loopback connection configuration") }
        return endpoint
    }

    private static func assertRunning(_ paths: LedgerPaths, status: ExternalMCPStatus) async throws {
        let client = try await connection(paths)
        try require(client.url.absoluteString == status.endpoint, "status and configuration endpoints differ")
        try require(try await initialize(client) == 200, "MCP initialization failed")
    }

    private static func initialize(_ endpoint: Endpoint) async throws -> Int {
        try await send(endpoint, body: """
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"Native MCP QA","version":"1"}}}
            """).1
    }

    private static func send(_ endpoint: Endpoint, body: String) async throws -> (Data, Int) {
        var request = URLRequest(url: endpoint.url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(endpoint.headers["Authorization"], forHTTPHeaderField: "Authorization")
        request.httpBody = Data(body.utf8)
        let (bytes, response) = try await URLSession.shared.data(for: request)
        return (bytes, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func requireDisabledConnection(_ paths: LedgerPaths) async throws {
        do { _ = try await ExternalMCPClient.connection(paths) }
        catch { return }
        throw CheckFailure("Disabled MCP returned credentials")
    }
}
