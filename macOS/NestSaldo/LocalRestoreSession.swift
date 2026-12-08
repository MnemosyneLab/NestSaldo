import Foundation
import Combine

@MainActor
final class LocalRestoreSession: ObservableObject {
    @Published private(set) var preview: LocalRestorePreview?

    func inspect(_ paths: LedgerPaths, source: URL) async throws {
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        preview = try await LocalDataClient.inspect(paths, source: source)
    }

    func discard(_ paths: LedgerPaths, candidate: LocalRestorePreview) async throws {
        guard preview?.token == candidate.token else { return }
        defer { preview = nil }
        try await LocalDataClient.discard(paths, token: candidate.token)
    }

    func install(_ paths: LedgerPaths, candidate: LocalRestorePreview, word: String,
                 acknowledged: Bool, chrome: Bool, format: Bool, requiresRestart: Bool = false) async throws -> LocalRestoreResult {
        guard preview?.token == candidate.token else { throw LedgerFailure.invalidResponse }
        defer { preview = nil }
        do {
            let outcome = try await LocalDataClient.restore(paths, token: candidate.token, confirmation: word,
                                                            acknowledged: acknowledged, chrome: chrome, format: format)
            if requiresRestart && !outcome.restartRequired { throw LedgerFailure.invalidResponse }
            return outcome
        } catch {
            try? await LocalDataClient.discard(paths, token: candidate.token)
            throw error
        }
    }
}
