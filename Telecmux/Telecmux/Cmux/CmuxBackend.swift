import Foundation

/// The original Telecmux transport behind the `RemoteBackend` protocol:
/// `cmux --json tree` for the board, `read-screen` / `send` + Enter
/// per surface, and `list-notifications` for the attention list.
struct CmuxBackend: RemoteBackend {
    let exec: RemoteExec

    var kind: BackendKind { .cmux }

    func probe() async throws {
        _ = try await exec(CmuxCommand.ping)
    }

    func board(selectedWorkspaceID: String?) async throws -> RemoteBoard {
        let tree = try Self.decode(CmuxTree.self, from: try await exec(CmuxCommand.treeJSON))
        // Notifications are optional: a failed call must not hide the panes.
        let notes = (try? Self.decode([CmuxNotification].self,
                                      from: try await exec(CmuxCommand.listNotificationsJSON))) ?? []
        return Self.buildBoard(tree: tree, notifications: notes, selectedWorkspaceID: selectedWorkspaceID)
    }

    static func buildBoard(tree: CmuxTree, notifications: [CmuxNotification],
                           selectedWorkspaceID: String?) -> RemoteBoard {
        let all = tree.windows.flatMap { $0.workspaces }
        let workspaces = all
            .map(CmuxWorkspace.init(from:))
            .sorted { $0.index < $1.index }
            .map { ws in
                RemoteWorkspace(id: ws.ref, title: ws.displayLabel, subtitle: nil,
                                pinned: ws.pinned, index: ws.index)
            }

        // Default to the workspace owning the focused pane, else the first.
        let selected: String? = {
            if let s = selectedWorkspaceID, all.contains(where: { $0.ref == s }) { return s }
            return all.first(where: { ws in ws.panes.contains(where: { $0.focused == true }) })?.ref
                ?? all.first?.ref
        }()

        var panes: [RemotePane] = []
        if let selected, let ws = all.first(where: { $0.ref == selected }) {
            panes = ws.panes.map { p in
                let surfaceTitle =
                    p.surfaces?.first(where: { $0.selectedInPane == true })?.title
                    ?? p.surfaces?.first?.title
                let surfaceRefs = p.surfaces?.map(\.ref) ?? []
                let target = p.selectedSurfaceRef ?? surfaceRefs.first ?? p.ref
                let idx = p.index ?? 0
                return RemotePane(
                    target: .terminal(target),
                    title: (surfaceTitle?.isEmpty == false ? surfaceTitle! : "Pane \(idx)"),
                    subtitle: p.ref,
                    index: idx,
                    focused: p.focused ?? false,
                    surfaceRefs: surfaceRefs
                )
            }
        }

        let attention = notifications.map { n in
            RemoteAttention(id: n.id, title: n.title ?? "(no title)", subtitle: n.subtitle,
                            body: n.body, isRead: n.isRead,
                            target: n.surfaceID.map(RemoteTarget.terminal),
                            workspaceID: n.workspaceID)
        }
        return RemoteBoard(workspaces: workspaces, selectedWorkspaceID: selected,
                           panes: panes, attention: attention)
    }

    func readScreen(_ target: RemoteTarget, lines: Int) async throws -> String {
        try await exec(CmuxCommand.readScreen(surfaceRef: target.ref, scrollback: true, lines: lines))
    }

    func submit(_ text: String, to target: RemoteTarget) async throws {
        _ = try await exec(CmuxCommand.send(surfaceRef: target.ref, text: text))
        _ = try await exec(CmuxCommand.sendKey(surfaceRef: target.ref, key: "enter"))
    }

    private static func decode<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        guard let data = raw.data(using: .utf8) else {
            throw RemoteBackendError(message: "non-utf8 cmux output")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
