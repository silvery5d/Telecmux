import Foundation

/// Drives Orca through its CLI over SSH exec.
///
/// Mapping onto the TeleOrca UI:
/// - workspace -> Orca worktree (`worktree ps`)
/// - pane      -> terminal handle (`terminal list`) or chat agent (`agent list`)
/// - screen    -> `terminal read --screen`
/// - attention -> agents whose state is `blocked` or `waiting`
/// Bots and chats live in `OrcaChats.swift`.
struct OrcaBackend: RemoteBackend {
    let exec: RemoteExec
    var cliPath: String = OrcaCommand.defaultCLIPath

    var kind: BackendKind { .orca }

    // MARK: - probe

    func probe() async throws {
        let out = try await exec(OrcaCommand.status(cli: cliPath))
        let status = try Self.decode(OrcaStatus.self, from: out)
        if status.runtime?.reachable == false {
            throw RemoteBackendError(
                message: "Orca is installed but not running. Open Orca on the Mac.",
                code: "not_running")
        }
    }

    // MARK: - board

    func board(selectedWorkspaceID: String?) async throws -> RemoteBoard {
        let out = try await exec(OrcaCommand.board(cli: cliPath))
        return try Self.parseBoard(out, selectedWorkspaceID: selectedWorkspaceID)
    }

    /// Splits the combined board output and builds a `RemoteBoard`.
    static func parseBoard(_ raw: String, selectedWorkspaceID: String?) throws -> RemoteBoard {
        let parts = raw.split(separator: OrcaCommand.recordSeparator, omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            throw RemoteBackendError(message: "Unexpected Orca board output (\(parts.count) parts)")
        }
        let wt = try decode(OrcaWorktreeList.self, from: String(parts[0]))
        let terms = try decode(OrcaTerminalList.self, from: String(parts[1]))
        // Agent listing is a nice-to-have; an older Orca without it still works.
        let agents = (try? decode(OrcaAgentList.self, from: String(parts[2])))?.agents ?? []
        return buildBoard(worktrees: wt.worktrees, terminals: terms.terminals,
                          agents: agents, selectedWorkspaceID: selectedWorkspaceID)
    }

    static func buildBoard(worktrees: [OrcaWorktree],
                           terminals: [OrcaTerminal],
                           agents: [OrcaAgent],
                           selectedWorkspaceID: String?) -> RemoteBoard {
        // Bots have their own screen; their home folders show up here only
        // if a terminal is open in them.
        let withTerminals = Set(terminals.compactMap(\.worktreeId))
        let botHomes = Set(worktrees.filter { $0.botHome == true }.map(\.worktreeId))
        let agents = agents.filter { !botHomes.contains($0.worktreeId ?? "") }
        let live = worktrees.filter {
            $0.isArchived != true && (!botHomes.contains($0.worktreeId) || withTerminals.contains($0.worktreeId))
        }
        let termCount = Dictionary(grouping: terminals, by: { $0.worktreeId ?? "" }).mapValues(\.count)
        let chatsBy = Dictionary(grouping: agents.filter(\.isChat), by: { $0.worktreeId ?? "" })
        let waitingBy = Set(agents.filter(\.needsPerson).compactMap(\.worktreeId))
        let workingBy = Set(agents.filter { $0.state == "working" }.compactMap(\.worktreeId))

        // Pinned first, then most recent activity.
        let sorted = live.sorted { a, b in
            if (a.isPinned ?? false) != (b.isPinned ?? false) { return a.isPinned ?? false }
            return (a.lastActivityAt ?? 0) > (b.lastActivityAt ?? 0)
        }
        let workspaces = sorted.enumerated().map { i, w in
            RemoteWorkspace(
                id: w.worktreeId,
                title: w.label,
                subtitle: w.repo,
                pinned: w.isPinned ?? false,
                index: i,
                needsAttention: waitingBy.contains(w.worktreeId),
                isWorking: workingBy.contains(w.worktreeId),
                itemCount: (termCount[w.worktreeId] ?? 0) + (chatsBy[w.worktreeId]?.count ?? 0)
            )
        }

        // Keep the user's pick if it still exists; otherwise default to the
        // most recently active worktree with a live terminal, then one with
        // any chat, then the first.
        let selected: String? = {
            if let s = selectedWorkspaceID, workspaces.contains(where: { $0.id == s }) { return s }
            return workspaces.first(where: { (termCount[$0.id] ?? 0) > 0 })?.id
                ?? workspaces.first(where: { ($0.itemCount ?? 0) > 0 })?.id
                ?? workspaces.first?.id
        }()

        var panes: [RemotePane] = []
        if let selected {
            let agentByTerminal = Dictionary(
                agents.compactMap { a in a.linkedTerminal.map { ($0, a) } },
                uniquingKeysWith: { a, _ in a })
            let terms = terminals
                .filter { $0.worktreeId == selected }
                .sorted { ($0.lastOutputAt ?? 0) > ($1.lastOutputAt ?? 0) }
            for t in terms {
                panes.append(RemotePane(
                    target: .terminal(t.handle),
                    title: t.label,
                    subtitle: t.previewTail,
                    index: panes.count,
                    focused: false,
                    status: agentByTerminal[t.handle]?.state,
                    writable: (t.writable ?? true) && (t.connected ?? true)
                ))
            }
            let chats = (chatsBy[selected] ?? []).sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
            for a in chats {
                panes.append(RemotePane(
                    target: .chat(a.orcaSessionId),
                    title: a.label,
                    subtitle: a.lastAssistantMessage.map { oneLine(MarkdownBlock.plainText($0), max: 120) },
                    index: panes.count,
                    status: a.state
                ))
            }
        }

        let titleByWorktree = Dictionary(workspaces.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let attention = agents
            .filter(\.needsPerson)
            .sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
            .map { a in
                RemoteAttention(
                    id: a.orcaSessionId,
                    title: a.worktreeId.flatMap { titleByWorktree[$0] } ?? a.workspace ?? a.label,
                    subtitle: [a.agent, a.state].compactMap { $0 }.joined(separator: " "),
                    body: a.lastAssistantMessage.map { oneLine(MarkdownBlock.plainText($0), max: 240) },
                    isRead: false,
                    target: a.isChat ? .chat(a.orcaSessionId) : a.linkedTerminal.map(RemoteTarget.terminal),
                    workspaceID: a.worktreeId
                )
            }

        return RemoteBoard(workspaces: workspaces, selectedWorkspaceID: selected,
                           panes: panes, attention: attention)
    }

    // MARK: - screen

    func readScreen(_ target: RemoteTarget, lines: Int) async throws -> String {
        let out = try await exec(OrcaCommand.readScreen(handle: target.ref, cli: cliPath))
        return Self.screenText(try Self.decode(OrcaTerminalRead.self, from: out))
    }

    static func screenText(_ read: OrcaTerminalRead) -> String {
        var rows = read.terminal.tail.map { row -> String in
            var r = Substring(row)
            while r.last == " " { r = r.dropLast() }
            return String(r)
        }
        while rows.last?.isEmpty == true { rows.removeLast() }
        return rows.joined(separator: "\n")
    }

    static func oneLine(_ s: String, max: Int) -> String {
        let flat = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > max ? String(flat.prefix(max)) + "…" : flat
    }

    // MARK: - input

    func submit(_ text: String, to target: RemoteTarget) async throws {
        let out = try await exec(OrcaCommand.terminalSend(handle: target.ref, text: text, cli: cliPath))
        guard try Self.decode(OrcaTerminalSend.self, from: out).send?.accepted != false else {
            throw RemoteBackendError(message: "Orca did not accept the input", code: "refused")
        }
    }

    // MARK: - decode

    /// Decodes an Orca envelope and returns its result, turning `ok:false`
    /// and empty output into readable errors.
    static func decode<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RemoteBackendError(
                message: "Orca CLI gave no output. Is Orca installed at \(OrcaCommand.defaultCLIPath)?",
                code: "no_output")
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw RemoteBackendError(message: "Orca output is not UTF-8")
        }
        let env: OrcaEnvelope<T>
        do {
            env = try JSONDecoder().decode(OrcaEnvelope<T>.self, from: data)
        } catch {
            let head = String(trimmed.prefix(160))
            throw RemoteBackendError(message: "Could not parse Orca output: \(head)", code: "parse")
        }
        if !env.ok || env.result == nil {
            let code = env.error?.code
            let msg = env.error?.message ?? code ?? "Orca reported an error"
            throw RemoteBackendError(message: Self.friendly(code: code, message: msg), code: code)
        }
        return env.result!
    }

    static func friendly(code: String?, message: String) -> String {
        switch code {
        case "terminal_handle_stale": "That terminal is gone (closed or restarted in Orca)"
        case "agent_unknown": "Orca no longer has this chat"
        default: message
        }
    }
}

/// `orca status --json`: only reachability matters.
struct OrcaStatus: Decodable {
    let app: App?
    let runtime: Runtime?

    struct App: Decodable { let running: Bool? }
    struct Runtime: Decodable {
        let state: String?
        let reachable: Bool?
        let appVersion: String?
    }
}
