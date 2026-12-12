import Foundation
import Observation

/// One chat's history, unsent draft and in-flight messages. Kept by
/// `HostLink`, so a queued message and a draft survive leaving the screen.
@MainActor
@Observable
final class ChatModel {
    let chatID: String
    private(set) var timeline = ChatTimeline()
    private(set) var isWorking = false
    private(set) var pendingQuestion = false
    private(set) var limited = false
    private(set) var hasLoaded = false
    private(set) var error: String?
    private(set) var limit = 40
    var draft = ""

    private let backend: any ChatBackend
    private var requested = 0
    private var applied = 0

    init(chatID: String, backend: any ChatBackend) {
        self.chatID = chatID
        self.backend = backend
    }

    /// More history can still be requested from Orca.
    var canLoadEarlier: Bool { limited && limit < OrcaCommand.maxHistory }
    /// Orca has older entries, but its CLI will not return them.
    var historyCutOff: Bool { limited && limit >= OrcaCommand.maxHistory }

    func refresh() async {
        requested += 1
        let ticket = requested
        do {
            let t = try await backend.transcript(chatID: chatID, limit: limit)
            guard ticket > applied else { return }   // a newer reply already landed
            applied = ticket
            timeline.update(t.entries)
            isWorking = t.isWorking
            pendingQuestion = t.pendingQuestion
            limited = t.limited
            hasLoaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            guard ticket > applied else { return }
            self.error = error.localizedDescription
        }
    }

    func loadEarlier() async {
        limit = OrcaCommand.maxHistory
        await refresh()
    }

    func poll() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(isWorking || !timeline.pending.isEmpty ? 2 : 4))
        }
    }

    func send(_ raw: String, steer: Bool = false) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let id = timeline.addPending(text)
        do {
            let delivery = try await backend.sendMessage(text, chatID: chatID, steer: steer)
            timeline.setPending(id, delivery == .queued ? .queued : .submitted)
        } catch let e as RemoteBackendError where e.code != RemoteBackendError.connectionLost {
            timeline.setPending(id, .failed(e.message))
        } catch {
            // Never resent automatically: it may have arrived.
            timeline.setPending(id, .unknown)
        }
        await refresh()
    }

    /// Put an unsent message back in the composer.
    func reclaim(_ message: PendingMessage) {
        draft = draft.isEmpty ? message.text : message.text + "\n" + draft
        timeline.removePending(message.id)
    }

    func dismiss(_ message: PendingMessage) { timeline.removePending(message.id) }
}
