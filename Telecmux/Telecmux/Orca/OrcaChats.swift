import Foundation

/// Bots and chats over the Orca CLI.
///
/// - A bot's chats are ordinary chat agents: the `id` in `orca bot chats`
///   is the `orcaSessionId` in `orca agent list`, so `agent read` and
///   `agent send` work on it. Orca starts the agent when a message arrives,
///   so its process does not have to be running.
/// - `agent send` speaks as the owner. (`orchestration send --to bot:` is
///   mail between agents and is not used here.)
/// - No `orca` command answers a question card, and a message sent while one
///   is pending is queued behind it. `OrcaBridge.swift` answers cards.
extension OrcaBackend: ChatBackend {
    func bots() async throws -> [BotSummary] {
        try Self.parseBots(try await exec(OrcaCommand.botList(cli: cliPath)))
    }

    static func parseBots(_ raw: String) throws -> [BotSummary] {
        let parts = raw.split(separator: OrcaCommand.recordSeparator, omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            throw RemoteBackendError(message: "Unexpected Orca output (\(parts.count) parts)", code: "parse")
        }
        return buildBots(bots: try decode(OrcaBotList.self, from: String(parts[0])).bots,
                         worktrees: try decode(OrcaWorktreeList.self, from: String(parts[1])).worktrees,
                         agents: try decode(OrcaAgentList.self, from: String(parts[2])).agents)
    }

    static func buildBots(bots: [OrcaBot], worktrees: [OrcaWorktree], agents: [OrcaAgent]) -> [BotSummary] {
        // Only the bot's home folder: worktrees it started for a job also
        // carry its name, but their agents are not its chats.
        let homes = Dictionary(worktrees.filter { $0.botHome == true }.compactMap { w in w.bot.map { ($0, w.worktreeId) } },
                               uniquingKeysWith: { a, _ in a })
        let chatsByHome = Dictionary(grouping: agents.filter(\.isChat), by: { $0.worktreeId ?? "" })

        return bots.map { bot in
            let chats = (homes[bot.name].flatMap { chatsByHome[$0] } ?? [])
                .sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
            return BotSummary(
                id: bot.id,
                name: bot.name,
                agent: bot.agent,
                specialty: bot.specialty,
                paused: bot.paused ?? false,
                status: chats.isEmpty ? .unavailable : BotStatus(agentStates: chats.map(\.state)),
                lastMessage: chats.lazy.compactMap(\.lastAssistantMessage).first { $0 != silentReply }
                    .map { oneLine(MarkdownBlock.plainText($0), max: 160) },
                updatedAt: chats.first?.updatedAt.map(date),
                chatIDs: chats.map(\.orcaSessionId)
            )
        }
        .sorted { ($0.updatedAt ?? .distantPast, $1.name) > ($1.updatedAt ?? .distantPast, $0.name) }
    }

    func chats(ofBot name: String) async throws -> [BotChat] {
        let out = try await exec(OrcaCommand.botChats(bot: name, cli: cliPath))
        return try Self.decode(OrcaBotChats.self, from: out).chats.map { c in
            BotChat(id: c.id,
                    title: c.title ?? "Chat",
                    isHome: c.home ?? false,
                    isClosed: c.closed ?? false,
                    lastActivityAt: c.lastActivityAt.map(Self.date),
                    preview: (c.lastSaid ?? c.lastAsked).map { Self.oneLine(MarkdownBlock.plainText($0), max: 80) })
        }
    }

    func transcript(chatID: String, limit: Int) async throws -> ChatTranscript {
        let out = try await exec(OrcaCommand.agentRead(id: chatID, limit: limit, cli: cliPath))
        return Self.transcript(try Self.decode(OrcaAgentRead.self, from: out))
    }

    static func transcript(_ read: OrcaAgentRead) -> ChatTranscript {
        let entries = read.entries.compactMap { e -> ChatEntry? in
            let text = (e.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch e.kind {
            case "tool":
                return .tool(name: e.name ?? "Tool", state: e.state ?? "")
            case "message" where !text.isEmpty:
                if e.role == "user" { return AgentMail(message: text).map(ChatEntry.mail) ?? .user(text) }
                return text == silentReply ? nil : .assistant(text)
            case "question":
                return .question(text.isEmpty ? "The agent is asking something." : text, pending: e.pending ?? false)
            case "error" where !text.isEmpty:
                return .error(text)
            default:
                // A kind this version does not know. If it is pending the
                // agent is stopped on it, so treat it like a question.
                if e.pending == true { return .question(text.isEmpty ? "The agent needs a decision." : text, pending: true) }
                return text.isEmpty ? nil : .note(text)
            }
        }
        return ChatTranscript(entries: entries, state: read.state, limited: read.limited ?? false)
    }

    func sendMessage(_ text: String, chatID: String, steer: Bool) async throws -> SendDelivery {
        let out = try await exec(OrcaCommand.agentSend(id: chatID, text: text, steer: steer, cli: cliPath))
        // Output that cannot be read does not prove the message was refused.
        let reply: OrcaAgentSend
        do {
            reply = try Self.decode(OrcaAgentSend.self, from: out)
        } catch let e as RemoteBackendError where e.code == "parse" {
            throw RemoteBackendError(message: e.message, code: RemoteBackendError.connectionLost)
        }
        guard reply.status == "accepted" else {
            throw RemoteBackendError(message: "Orca did not take the message (\(reply.status ?? "no status"))",
                                     code: "refused")
        }
        return reply.receipt?.delivery == "admitted_queued" ? .queued : .submitted
    }

    static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }
}
