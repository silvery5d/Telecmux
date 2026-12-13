import SwiftUI

/// Worktrees (or cmux workspaces) and what is in the selected one:
/// terminals, plus chats that do not belong to a bot. The secondary screen
/// for an Orca host, the main one for a cmux host.
///
/// The workspace picker is query-only: it never changes the Mac's focus.
struct PaneBoardView: View {
    let link: HostLink
    @State private var controller: RemoteController

    init(link: HostLink) {
        self.link = link
        _controller = State(initialValue: RemoteController(link: link))
    }

    private var isOrca: Bool { controller.backendKind == .orca }

    var body: some View {
        Group {
            switch controller.state {
            case .unknown:
                ProgressView("Connecting to \(link.host.displayName)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                boardList
            case .unreachable(let error):
                if isOrca || error.problem != nil {
                    ConnectionHelp(error: error) { Task { await start() } }
                } else {
                    cmuxHelp(error.message)
                }
            }
        }
        .navigationTitle(isOrca ? "Worktrees" : link.host.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await start() }
        .onDisappear { controller.stopPolling() }
    }

    private func start() async {
        await controller.probe()
        guard !Task.isCancelled, controller.state == .ready else { return }
        controller.startBoardPolling(interval: 3)
    }

    private var selectedWorkspace: RemoteWorkspace? {
        controller.workspaces.first { $0.id == controller.selectedWorkspaceID }
    }

    private var boardList: some View {
        List {
            if let error = controller.lastError {
                ErrorBanner(error: error)
            }
            ForEach(link.rejected, id: \.address) { RejectedKeyNote(rejected: $0) }

            Section { workspacePicker }

            let unread = controller.attention.filter { !$0.isRead }
            if !unread.isEmpty {
                Section("Waiting (\(unread.count))") {
                    ForEach(unread.prefix(10)) { note in
                        if let target = note.target {
                            NavigationLink(value: route(target, title: note.title)) { attentionRow(note) }
                        } else {
                            attentionRow(note)
                        }
                    }
                }
            }

            Section(selectedWorkspace?.displayLabel ?? "Terminals") {
                if controller.panes.isEmpty {
                    Text(isOrca ? "No terminals or chats in this worktree" : "No panes in this workspace")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(controller.panes.sorted { $0.index < $1.index }) { pane in
                        NavigationLink(value: route(pane)) { paneRow(pane) }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await controller.refreshBoard() }
    }

    private func route(_ pane: RemotePane) -> Route {
        pane.isChat ? .chat(link.host, id: pane.target.ref, title: pane.title) : .terminal(link.host, pane)
    }

    private func route(_ target: RemoteTarget, title: String) -> Route {
        route(controller.panes.first { $0.target == target || $0.surfaceRefs.contains(target.ref) }
              ?? RemotePane(target: target, title: title))
    }

    private var workspacePicker: some View {
        Menu {
            ForEach(controller.workspaces) { ws in
                Button { Task { await controller.selectWorkspace(ws.id) } } label: {
                    Text(menuLabel(ws))
                    if ws.needsAttention { Text("Needs you") }
                    else if ws.isWorking { Text("Working") }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Icon(Icons.folder, size: 16).foregroundStyle(.secondary)
                Text(selectedWorkspace.map(menuLabel) ?? "Select a workspace")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Icon(Icons.chevronDown, size: 11).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
    }

    private func menuLabel(_ ws: RemoteWorkspace) -> String {
        guard let sub = ws.subtitle, !sub.isEmpty, sub != ws.title else { return ws.displayLabel }
        return "\(ws.displayLabel)  (\(sub))"
    }

    private func attentionRow(_ note: RemoteAttention) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(note.title)
            if let detail = note.body ?? note.subtitle {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
    }

    private func paneRow(_ pane: RemotePane) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(pane.isChat ? Icons.chat : Icons.terminal, size: 15)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pane.title).lineLimit(1)
                    if pane.status != nil { StatusPill(status: BotStatus(agentStates: [pane.status])) }
                }
                if let sub = pane.subtitle, !sub.isEmpty {
                    Text(CmuxScreenHighlighter.withNerdGlyphs(sub, size: 11))
                        .font(pane.isChat ? .caption2 : .caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func cmuxHelp(_ message: String) -> some View {
        VStack(spacing: 14) {
            Icon(Icons.warning, size: 40).foregroundStyle(.orange)
            Text("cmux unreachable").font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 6) {
                Text("On the Mac, check that:").bold()
                Text("1. cmux is open and on PATH for non-interactive shells")
                Text("2. Settings, Automation, Socket control mode is \"Automation mode\"")
                Text("3. cmux was relaunched after changing it")
            }
            .font(.footnote)
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
            Button("Try again") { Task { await start() } }.buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
