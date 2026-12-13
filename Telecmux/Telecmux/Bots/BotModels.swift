import Foundation

/// What a bot (or chat) is doing, as a messaging-style status.
enum BotStatus: Equatable, Hashable {
    case working
    case needsPerson
    case idle
    /// No chat Orca can read or send to.
    case unavailable

    init(agentStates: [String?]) {
        if agentStates.contains(where: { $0 == "blocked" || $0 == "waiting" }) { self = .needsPerson }
        else if agentStates.contains("working") { self = .working }
        else { self = .idle }
    }
}

/// One row of the bot list.
struct BotSummary: Identifiable, Hashable {
    let id: String
    let name: String
    var agent: String? = nil
    var specialty: String? = nil
    var paused = false
    var status: BotStatus = .idle
    var lastMessage: String? = nil
    var updatedAt: Date? = nil
    /// Open chats, most recent first, by Orca session id.
    var chatIDs: [String] = []
}

/// One of a bot's chats (`orca bot chats`). `id` is its Orca session id.
struct BotChat: Identifiable, Hashable {
    let id: String
    let title: String
    let isHome: Bool
    let isClosed: Bool
    var lastActivityAt: Date? = nil
    var preview: String? = nil

    var displayTitle: String { isHome ? "Home Chat" : title }

    /// Home Chat if it is open, else the most recent open chat.
    static func preferred(in chats: [BotChat]) -> BotChat? {
        let open = chats.filter { !$0.isClosed }
        return open.first(where: \.isHome)
            ?? open.max { ($0.lastActivityAt ?? .distantPast) < ($1.lastActivityAt ?? .distantPast) }
    }
}

/// One entry of a chat's history, as Orca reports it. Orca gives entries no
/// id and no time.
enum ChatEntry: Equatable {
    case user(String)
    case assistant(String)
    /// Mail from other agents or from Orca. History files it under the user
    /// role, but the owner did not write it.
    case mail(AgentMail)
    case tool(name: String, state: String)
    /// A question card. `pending` means the agent is stopped on it.
    case question(String, pending: Bool)
    case error(String)
    case note(String)
}

struct AgentMail: Equatable {
    let subject: String
    let body: String

    /// Orca delivers mail as a user message that starts with
    /// `──── From: NAME (address) (type) ────` and a `Subject:` line.
    /// Several mails can arrive in one message.
    init?(message text: String) {
        guard text.hasPrefix("──── From: ") else { return nil }
        var subjects: [String] = [], body: [String] = []
        var inHeader = false
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("──── From: ") {
                inHeader = true
            } else if inHeader, line.hasPrefix("Subject: ") {
                subjects.append(String(line.dropFirst("Subject: ".count)))
                inHeader = false
            } else if line.hasPrefix("[Payload: ") || line.hasPrefix("[Agent mail. ")
                        || (line.hasPrefix("────") && line.allSatisfy { $0 == "─" }) {
                continue   // plumbing meant for the agent
            } else {
                body.append(line)
            }
        }
        subject = subjects.isEmpty ? "No subject" : subjects.joined(separator: "; ")
        self.body = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What a bot writes when mail needs no answer. Not meant to be read.
let silentReply = "NO_REPLY"

struct ChatTranscript: Equatable {
    var entries: [ChatEntry]
    /// working / done; absent while a question is pending, or when unknown.
    var state: String?
    /// Older entries exist beyond the ones returned.
    var limited: Bool

    var pendingQuestion: Bool {
        entries.contains { if case .question(_, pending: true) = $0 { true } else { false } }
    }

    var isWorking: Bool {
        if pendingQuestion { return false }
        if let state { return state == "working" }
        return entries.contains { if case .tool(_, "running") = $0 { true } else { false } }
    }
}

/// What Orca said about a sent message.
enum SendDelivery: Equatable {
    case submitted
    /// Waiting behind the running turn (or behind a pending question).
    case queued
}

/// Chat operations. Separate from `RemoteBackend` because only Orca has them.
protocol ChatBackend: Sendable {
    func bots() async throws -> [BotSummary]
    func chats(ofBot name: String) async throws -> [BotChat]
    func transcript(chatID: String, limit: Int) async throws -> ChatTranscript
    /// Sends as the owner. `steer` joins the running turn instead of queueing.
    func sendMessage(_ text: String, chatID: String, steer: Bool) async throws -> SendDelivery
    /// Questions and approvals the agent is stopped on right now.
    func openCards(chatID: String) async throws -> [AgentCard]
    func reply(_ reply: CardReply, to card: AgentCard, chatID: String) async throws -> CardOutcome
}
