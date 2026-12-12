import Foundation

/// Runs `Resources/orca-bridge.js` in Orca's bundled Node on the Mac, for
/// what the `orca` command cannot do: bot pictures and answering cards.
///
/// This is an internal interface of Orca, so it stays separate from the
/// documented CLI calls, and any surprise becomes an `unsupported` error.
struct OrcaBridge: Sendable {
    let exec: RemoteExec
    var cliPath: String = OrcaCommand.defaultCLIPath

    static let unsupported = "unsupported"
    private static let cliSuffix = "/Contents/Resources/bin/orca"

    static let script: Data? = Bundle.main.url(forResource: "orca-bridge", withExtension: "js")
        .flatMap { try? Data(contentsOf: $0) }

    /// Script and request both travel as base64, so nothing the owner types
    /// ever becomes shell or script text.
    static func command(request: Data, cli: String) -> String? {
        let argument = shellQuote(request.base64EncodedString())
        guard cli.hasSuffix(cliSuffix) else {
            // scripts/fake-orca.py answers the same requests itself.
            return "\(shellQuote(cli)) bridge \(argument) || true"
        }
        guard let script else { return nil }
        let node = shellQuote(String(cli.dropLast(cliSuffix.count)) + "/Contents/MacOS/Orca")
        return "printf %s \(shellQuote(script.base64EncodedString())) | base64 -d | "
            + "env -u NODE_OPTIONS ELECTRON_RUN_AS_NODE=1 \(node) - \(argument) || true"
    }

    struct Reply<Result: Decodable>: Decodable {
        let ok: Bool
        let orcaVersion: String?
        let result: Result?
        let error: OrcaError?
    }

    func call<Request: Encodable, Result: Decodable>(_ request: Request, as: Result.Type) async throws -> Result {
        let body = try JSONEncoder().encode(request)
        guard let command = Self.command(request: body, cli: cliPath) else {
            throw RemoteBackendError(message: "The app is missing its Orca helper", code: Self.unsupported)
        }
        return try Self.decode(Result.self, from: try await exec(command))
    }

    private struct Version: Decodable { let orcaVersion: String? }

    static func decode<Result: Decodable>(_: Result.Type, from raw: String) throws -> Result {
        let reply: Reply<Result>
        do {
            reply = try JSONDecoder().decode(Reply<Result>.self, from: Data(raw.utf8))
        } catch {
            // Read the version on its own, for the small print.
            let version = (try? JSONDecoder().decode(Version.self, from: Data(raw.utf8)))?.orcaVersion
            throw RemoteBackendError(message: "Unexpected reply" + suffix(version), code: unsupported)
        }
        guard reply.ok, let result = reply.result else {
            throw RemoteBackendError(message: (reply.error?.message ?? "Orca gave no result") + suffix(reply.orcaVersion),
                                     code: reply.error?.code ?? unsupported)
        }
        return result
    }

    private static func suffix(_ version: String?) -> String {
        " (Orca \(version ?? "version unknown"))"
    }
}

// MARK: - cards

struct OrcaCardList: Decodable {
    let fence: Int
    let cards: [Card]

    struct Card: Decodable {
        let itemId: String
        let revision: Int
        let body: Body
    }

    struct Body: Decodable {
        let kind: String
        // question
        let question: String?
        let questions: [Question]?
        let freeTextQuestionId: String?
        // approval
        let title: String?
        let displayName: String?
        let toolName: String?
        let description: String?
        let decisionReason: String?
        let blockedPath: String?
        let subject: Subject?
        let detail: String?
        // both
        let options: [Option]?
    }

    struct Question: Decodable {
        let id: String
        let question: String
        let header: String?
        let multiSelect: Bool
        let options: [Option]
        let freeTextQuestionId: String?
        let skippable: Bool?
    }

    struct Option: Decodable {
        let id: String
        let label: String
        let description: String?
        let preview: String?
        let intent: String?
    }

    struct Subject: Decodable {
        let kind: String
        let text: String?
    }
}

extension OrcaCardList {
    func agentCards() throws -> [AgentCard] {
        try cards.map { card in
            let body: AgentCard.Body
            switch card.body.kind {
            case "question": body = .question(Self.questions(card.body))
            case "approval": body = .approval(Self.approval(card.body))
            default: throw RemoteBackendError(message: "Unknown card kind", code: OrcaBridge.unsupported)
            }
            return AgentCard(itemID: card.itemId, revision: card.revision, fence: fence, body: body)
        }
    }

    private static func questions(_ b: Body) -> [AgentCard.Question] {
        if let list = b.questions, !list.isEmpty {
            return list.map { q in
                AgentCard.Question(id: q.id, text: q.question, header: q.header, multiSelect: q.multiSelect,
                                   options: q.options.map(option), allowsText: q.freeTextQuestionId != nil,
                                   skippable: q.skippable ?? false)
            }
        }
        // A card without `questions` is one single-choice question, which
        // Orca itself calls "q1" unless it names it.
        return [AgentCard.Question(id: b.freeTextQuestionId ?? "q1", text: b.question ?? "",
                                   options: (b.options ?? []).map(option), allowsText: b.freeTextQuestionId != nil)]
    }

    private static func option(_ o: Option) -> AgentCard.Option {
        let detail = [o.description, o.preview].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        return AgentCard.Option(id: o.id, label: o.label, detail: detail.isEmpty ? nil : detail)
    }

    private static func approval(_ b: Body) -> AgentCard.Approval {
        let content = fullContent(b)
        // By intent, not label: "for this session" is a standing permission
        // and is never offered.
        func pick(_ intent: String) -> AgentCard.Option? { b.options?.first { $0.intent == intent }.map(option) }
        return AgentCard.Approval(
            title: b.title ?? "Approval",
            notes: [b.displayName ?? b.toolName, b.description, b.decisionReason,
                    b.blockedPath.map { "Path: \($0)" }].compactMap { $0 }.filter { !$0.isEmpty },
            content: content,
            allow: content == nil ? nil : pick("allow_once"),
            deny: pick("reject_once"))
    }

    /// Orca cuts a tool call's text at 4000 characters, and marks longer
    /// texts it had to shorten.
    static let detailLimit = 4000

    private static func fullContent(_ b: Body) -> String? {
        let text: String?
        if let subject = b.subject {
            text = subject.kind == "plan" ? subject.text : nil
        } else if b.toolName != nil, let detail = b.detail, detail.utf16.count < detailLimit - 1 {
            text = detail
        } else {
            // Without a tool name the text may be a reason, not the action.
            text = nil
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.contains("[Orca: output truncated") else { return nil }
        return text
    }
}

struct OrcaCardAnswer: Encodable {
    let op = "answer"
    let sessionId: String
    let kind: String
    let itemId: String
    let revision: Int
    let fence: Int
    var optionId: String?
    var answers: [Answer]?

    struct Answer: Encodable {
        let questionId: String
        let optionIds: [String]
        let other: String?
    }

    init(_ reply: CardReply, to card: AgentCard, sessionID: String) {
        sessionId = sessionID
        itemId = card.itemID
        revision = card.revision
        fence = card.fence
        switch (card.body, reply) {
        case (.question(let questions), .answers(let given)):
            kind = "question"
            // One entry per question, skipped ones included and empty.
            answers = questions.map { q in
                let a = given[q.id] ?? QuestionAnswer()
                return Answer(questionId: q.id, optionIds: a.optionIDs, other: a.trimmedText.isEmpty ? nil : a.trimmedText)
            }
        case (.question, .option(let id)):
            kind = "question"
            optionId = id
        case (.approval, .option(let id)):
            kind = "approval"
            optionId = id
        case (.approval, .answers):
            kind = "approval"   // no option: Orca refuses it
        }
    }
}

struct OrcaCardAnswerReply: Decodable {
    let accepted: Bool
    let code: String?
    let reason: String?
    let message: String?

    var outcome: CardOutcome {
        if accepted { return .accepted }
        switch (code, reason) {
        case ("card_changed", _), ("agent_session_item_revision_stale", _), ("agent_session_already_resolved", _),
             (_, "promptGone"), (_, "promptOwnerEnded"), (_, "fenceStale"):
            return .changed
        default:
            return .refused(message ?? code ?? "no reason given")
        }
    }
}

extension OrcaBackend {
    var bridge: OrcaBridge { OrcaBridge(exec: exec, cliPath: cliPath) }

    private struct CardsRequest: Encodable { let op = "cards"; let sessionId: String }

    func openCards(chatID: String) async throws -> [AgentCard] {
        try await bridge.call(CardsRequest(sessionId: Self.sessionID(chatID)), as: OrcaCardList.self).agentCards()
    }

    func reply(_ reply: CardReply, to card: AgentCard, chatID: String) async throws -> CardOutcome {
        let request = OrcaCardAnswer(reply, to: card, sessionID: Self.sessionID(chatID))
        return try await bridge.call(request, as: OrcaCardAnswerReply.self).outcome
    }

    private static func sessionID(_ id: String) -> String {
        id.hasPrefix(RemoteTarget.chatPrefix) ? String(id.dropFirst(RemoteTarget.chatPrefix.count)) : id
    }
}

// MARK: - avatars

struct OrcaAvatarList: Decodable {
    let avatars: [Entry]

    struct Entry: Decodable {
        let id: String
        /// Changes whenever the picture does.
        let key: String
        let mascot: Bool
        let color: String?
        /// Left out when the phone already has this key.
        let image: String?
    }
}

extension OrcaBackend {
    private struct AvatarsRequest: Encodable { let op = "avatars"; let known: [String: String] }

    func avatars(known: [String: String]) async throws -> [OrcaAvatarList.Entry] {
        try await bridge.call(AvatarsRequest(known: known), as: OrcaAvatarList.self).avatars
    }
}
