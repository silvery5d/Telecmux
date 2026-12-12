import Foundation
import Observation

@MainActor
@Observable
final class BotListModel {
    private(set) var bots: [BotSummary] = []
    private(set) var hasLoaded = false
    private(set) var error: RemoteBackendError?

    private let backend: any ChatBackend

    init(backend: any ChatBackend) { self.backend = backend }

    func refresh() async {
        do {
            bots = try await backend.bots()
            hasLoaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = .wrap(error)
        }
    }

    /// Runs until the calling view's task is cancelled.
    func poll() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(4))
        }
    }
}
