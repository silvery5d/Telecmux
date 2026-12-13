import Foundation
import Observation

/// The open cards of one chat and what the owner has picked so far. An
/// answer leaves only from `reply`, which only a tap calls; nothing here
/// answers by itself or sends twice.
@MainActor
@Observable
final class CardDesk {
    enum Status: Equatable {
        case none
        case ready([AgentCard])
        /// Cannot be answered here. The reason goes in small print.
        case unavailable(String)
    }

    private(set) var status: Status = .none
    /// What became of the last answer, until the next answer or message.
    private(set) var notice: String?
    /// Card an answer is on its way for.
    private(set) var sending: String?
    var answers: [String: [String: QuestionAnswer]] = [:]

    private let chatID: String
    private let backend: any ChatBackend

    init(chatID: String, backend: any ChatBackend) {
        self.chatID = chatID
        self.backend = backend
    }

    /// Re-reads the cards. `pending` is what the chat history says; asking
    /// Orca for the cards is only worth it then.
    func refresh(pending: Bool) async {
        guard pending else {
            status = .none
            answers = [:]
            return
        }
        do {
            show(try await backend.openCards(chatID: chatID))
        } catch is CancellationError {
        } catch let e as RemoteBackendError
            where e.code == RemoteBackendError.connectionLost || e.code == RemoteBackendError.unreachable {
            // The chat shows the connection problem; keep what is on screen.
        } catch {
            status = .unavailable(error.localizedDescription)
        }
    }

    private func show(_ cards: [AgentCard]) {
        status = cards.isEmpty ? .none : .ready(cards)
        answers = answers.filter { key, _ in cards.contains { $0.id == key } }
    }

    func reply(_ reply: CardReply, to card: AgentCard) async {
        guard sending == nil else { return }
        sending = card.id
        notice = nil
        defer { sending = nil }
        do {
            switch try await backend.reply(reply, to: card, chatID: chatID) {
            case .accepted:
                remove(card)
            case .changed:
                notice = "This was already answered or has changed. Nothing was sent."
                await refresh(pending: true)
            case .refused(let reason):
                notice = "Orca did not take the answer: \(reason)"
                await refresh(pending: true)
            }
        } catch {
            await settle(card, after: error)
        }
    }

    /// The reply got lost. Look at the card instead of sending again.
    private func settle(_ card: AgentCard, after error: Error) async {
        do {
            let open = try await backend.openCards(chatID: chatID)
            show(open)
            notice = open.contains { $0.id == card.id }
                ? "The answer did not arrive; the question is still open. Send it again if you want to."
                : "The connection broke while sending. The question is no longer open, so it was answered."
        } catch {
            notice = "The connection broke while sending, and the question could not be checked. Look at it again before you answer."
        }
    }

    func clearNotice() { notice = nil }

    private func remove(_ card: AgentCard) {
        guard case .ready(let cards) = status else { return }
        show(cards.filter { $0.id != card.id })
    }
}
