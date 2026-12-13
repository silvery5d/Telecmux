import Foundation

/// Tries the addresses of one Mac and keeps the first that works. Each gets
/// a head start on the next one, unless it fails sooner. Does not wait for
/// the losers: an address on another network can take seconds to give up.
@MainActor
final class AddressRace<Connection> {
    struct AllFailed: Error { let errors: [Error] }

    private let count: Int
    private let attempt: @MainActor (Int) async throws -> Connection
    private let discard: @MainActor (Connection) -> Void

    private var outcome: Result<(index: Int, connection: Connection), Error>?
    private var failures: [Int: Error] = [:]
    private var headStarts: [Task<Void, Never>] = []
    private var waiter: CheckedContinuation<Void, Never>?

    /// What the addresses that failed before the winner said.
    var earlierFailures: [Error] { failures.sorted { $0.key < $1.key }.map(\.value) }

    /// `discard` gets a connection that came up after the race was over.
    init(_ count: Int,
         attempt: @escaping @MainActor (Int) async throws -> Connection,
         discard: @escaping @MainActor (Connection) -> Void) {
        self.count = count
        self.attempt = attempt
        self.discard = discard
    }

    func run(headStart: Duration) async throws -> (index: Int, connection: Connection) {
        for index in 0..<count {
            let wait = Task<Void, Never> { try? await Task.sleep(for: headStart * index) }
            headStarts.append(wait)
            Task {
                await wait.value
                guard outcome == nil else { return }
                do {
                    let connection = try await attempt(index)
                    if outcome == nil { finish(.success((index, connection))) } else { discard(connection) }
                } catch {
                    failures[index] = error
                    if failures.count == count {
                        finish(.failure(AllFailed(errors: earlierFailures)))
                    } else if index + 1 < count {
                        headStarts[index + 1].cancel()
                    }
                }
            }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter = $0; if outcome != nil { wake() } }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
        return try outcome!.get()
    }

    private func finish(_ result: Result<(index: Int, connection: Connection), Error>) {
        guard outcome == nil else { return }
        outcome = result
        headStarts.forEach { $0.cancel() }
        wake()
    }

    private func wake() {
        waiter?.resume()
        waiter = nil
    }
}
