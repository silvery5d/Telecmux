import Foundation

/// A question or approval the agent is stopped on, as Orca holds it.
/// `itemID`, `revision` and `fence` name exactly this card in exactly this
/// state; an answer carries all three.
struct AgentCard: Identifiable, Equatable {
    struct Option: Equatable, Identifiable {
        let id: String
        let label: String
        var detail: String? = nil
    }

    struct Question: Equatable, Identifiable {
        let id: String
        let text: String
        var header: String? = nil
        var multiSelect = false
        var options: [Option] = []
        var allowsText = false
        var skippable = false
    }

    struct Approval: Equatable {
        let title: String
        /// Tool, reason, blocked path: short lines that explain the request.
        var notes: [String] = []
        /// Exactly what would run or be accepted, in full. Nil when this app
        /// cannot be sure it has all of it; then there is no allow button.
        let content: String?
        /// One-time allow. Nil when not offered or `content` is nil.
        let allow: Option?
        let deny: Option?
    }

    enum Body: Equatable {
        case question([Question])
        case approval(Approval)
    }

    let itemID: String
    let revision: Int
    let fence: Int
    let body: Body

    var id: String { "\(itemID)#\(revision)#\(fence)" }
}

/// What the owner picked for one question.
struct QuestionAnswer: Equatable {
    var optionIDs: [String] = []
    var text = ""

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isEmpty: Bool { optionIDs.isEmpty && trimmedText.isEmpty }

    /// Single choice takes one option or a text, never both.
    mutating func toggle(_ option: String, multiSelect: Bool) {
        if let i = optionIDs.firstIndex(of: option) {
            optionIDs.remove(at: i)
        } else if multiSelect {
            optionIDs.append(option)
        } else {
            optionIDs = [option]
            text = ""
        }
    }

    mutating func write(_ new: String, multiSelect: Bool) {
        text = new
        if !multiSelect, !trimmedText.isEmpty { optionIDs = [] }
    }
}

enum CardReply: Equatable {
    case answers([String: QuestionAnswer])
    case option(String)
}

enum CardOutcome: Equatable {
    case accepted
    /// Orca says this card was already answered, replaced or withdrawn.
    case changed
    case refused(String)
}

extension [AgentCard.Question] {
    /// Orca wants every question answered unless it may be skipped, and at
    /// least one answer.
    func canSend(_ answers: [String: QuestionAnswer]) -> Bool {
        let given = filter { !(answers[$0.id]?.isEmpty ?? true) }
        return !given.isEmpty && allSatisfy { q in q.skippable || given.contains(q) }
    }
}
