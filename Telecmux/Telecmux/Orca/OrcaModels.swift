import Foundation

/// Mirrors the Orca CLI `--json` replies (verified against Orca 1.4.301:
/// `worktree ps`, `terminal list`, `terminal read --screen`, `terminal send`,
/// `agent list`, `agent read`, `agent send`, `bot list`, `bot chats`). Every reply is `{"id","ok","result"|"error"}`.
/// Decoding is permissive: only the fields TeleOrca shows are modelled, and
/// all but the identifiers are optional so schema drift degrades gracefully.

struct OrcaEnvelope<Result: Decodable>: Decodable {
    let id: String?
    let ok: Bool
    let result: Result?
    let error: OrcaError?
}

struct OrcaError: Decodable, Equatable {
    let code: String?
    let message: String?
}

// MARK: - worktree ps

struct OrcaWorktreeList: Decodable {
    let worktrees: [OrcaWorktree]
    let totalCount: Int?
    let truncated: Bool?
}

struct OrcaWorktree: Decodable, Hashable {
    let worktreeId: String
    let workspaceKind: String?
    let repo: String?
    let path: String?
    let branch: String?
    let displayName: String?
    /// The bot this belongs to: its home folder, or work it started.
    let bot: String?
    /// True only for the bot's own home folder.
    let botHome: Bool?
    let isPinned: Bool?
    let isActive: Bool?
    let isArchived: Bool?
    let unread: Bool?
    let liveTerminalCount: Int?
    /// inactive / active / working / ...
    let status: String?
    let lastActivityAt: Double?
    let agents: [OrcaWorktreeAgent]?

    /// `refs/heads/foo` -> `foo`.
    var shortBranch: String? {
        guard let b = branch, !b.isEmpty else { return nil }
        return b.hasPrefix("refs/heads/") ? String(b.dropFirst("refs/heads/".count)) : b
    }

    var label: String {
        if let d = displayName, !d.isEmpty { return d }
        if let b = shortBranch { return b }
        if let p = path, !p.isEmpty { return (p as NSString).lastPathComponent }
        return worktreeId
    }
}

struct OrcaWorktreeAgent: Decodable, Hashable {
    let orcaSessionId: String?
    let state: String?
    let agentType: String?
}

// MARK: - terminal list

struct OrcaTerminalList: Decodable {
    let terminals: [OrcaTerminal]
    let totalCount: Int?
    let truncated: Bool?
}

struct OrcaTerminal: Decodable, Hashable {
    let handle: String
    let worktreeId: String?
    let worktreePath: String?
    let branch: String?
    let title: String?
    /// Custom tab title (`terminal create --title`); preferred over `title`.
    let paneTitle: String?
    let connected: Bool?
    let writable: Bool?
    let lastOutputAt: Double?
    let preview: String?

    var label: String {
        if let p = paneTitle, !p.isEmpty { return p }
        if let t = title, !t.isEmpty { return t }
        return handle
    }

    /// Last non-blank line of the preview, trimmed — a one-line row subtitle.
    var previewTail: String? {
        guard let preview else { return nil }
        return preview
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last(where: { !$0.isEmpty })
    }
}

// MARK: - terminal read

struct OrcaTerminalRead: Decodable {
    let terminal: Payload

    struct Payload: Decodable {
        let handle: String
        let status: String?
        let tail: [String]
        let source: String?
        let truncated: Bool?
    }
}

// MARK: - terminal send

struct OrcaTerminalSend: Decodable {
    let send: Receipt?

    struct Receipt: Decodable {
        let accepted: Bool?
        let bytesWritten: Int?
    }
}

// MARK: - agent send

struct OrcaAgentSend: Decodable {
    /// `accepted` when the chat took the message.
    let status: String?
    let receipt: Receipt?

    struct Receipt: Decodable {
        let requestId: String?
        /// `admitted_submitted` or `admitted_queued`.
        let delivery: String?
    }
}

// MARK: - bots

struct OrcaBotList: Decodable {
    let bots: [OrcaBot]
}

struct OrcaBot: Decodable, Hashable {
    let id: String
    let name: String
    let agent: String?
    let paused: Bool?
    let specialty: String?
}

struct OrcaBotChats: Decodable {
    let chats: [Chat]

    struct Chat: Decodable, Hashable {
        /// Same value as `orcaSessionId` in `agent list`.
        let id: String
        let title: String?
        let lastActivityAt: Double?
        let lastAsked: String?
        let lastSaid: String?
        let home: Bool?
        let closed: Bool?
    }
}

// MARK: - agent list

struct OrcaAgentList: Decodable {
    let agents: [OrcaAgent]
}

struct OrcaAgent: Decodable, Hashable {
    let orcaSessionId: String
    /// chat / terminal
    let kind: String?
    /// claude / codex / ...
    let agent: String?
    /// working / blocked / waiting / done
    let state: String?
    let worktreeId: String?
    let workspace: String?
    let repo: String?
    let title: String?
    let lastAssistantMessage: String?
    let updatedAt: Double?
    /// Terminal agents may name their terminal; not seen in chat entries.
    let terminalHandle: String?
    let handle: String?

    var isChat: Bool { kind == nil || kind == "chat" }
    var needsPerson: Bool { state == "blocked" || state == "waiting" }
    var linkedTerminal: String? { terminalHandle ?? handle }
    var address: String { RemoteTarget.chatPrefix + orcaSessionId }

    var label: String {
        if let t = title, !t.isEmpty { return t }
        return agent ?? orcaSessionId
    }
}

// MARK: - agent read

struct OrcaAgentRead: Decodable {
    let orcaSessionId: String?
    let kind: String?
    /// working / done; absent while a question is pending.
    let state: String?
    let limited: Bool?
    let entries: [Entry]

    struct Entry: Decodable, Hashable {
        /// message / tool / question / error / ...
        let kind: String?
        let role: String?
        let text: String?
        let name: String?
        let state: String?
        /// Questions only: still waiting for an answer.
        let pending: Bool?
    }
}
