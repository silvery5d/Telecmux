import SwiftUI

/// Every screen reachable from the host list.
enum Route: Hashable {
    /// Bots for an Orca host, the pane board for a cmux host.
    case home(Host)
    case bot(Host, id: String, name: String, chatIDs: [String])
    case chat(Host, id: String, title: String)
    case board(Host)
    case terminal(Host, RemotePane)

    var host: Host {
        switch self {
        case .home(let host), .board(let host), .bot(let host, _, _, _),
             .chat(let host, _, _), .terminal(let host, _): host
        }
    }
}

/// Root screen: the Macs. With a single Mac the app opens it directly.
struct HostListView: View {
    @Environment(DataStore.self) private var dataStore
    @Environment(HostLinks.self) private var links
    @State private var path: [Route] = []
    @State private var openedOnLaunch = false
    @State private var showingNewHost = false
    @State private var showingSettings = false
    @State private var editingHost: Host?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if dataStore.hosts.isEmpty {
                    ContentUnavailableView {
                        Label { Text("No Macs yet") } icon: { Icon(Icons.computer, size: 44) }
                    } description: {
                        Text("Add the Mac that runs Orca to chat with its bots.")
                    } actions: {
                        Button("Add a Mac") { showingNewHost = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    hostList
                }
            }
            .navigationTitle("TeleOrca")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingSettings = true } label: { Icon(Icons.settings) }
                        .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingNewHost = true } label: { Icon(Icons.plus) }
                        .accessibilityLabel("Add a Mac")
                }
            }
            .navigationDestination(for: Route.self) { route in
                destination(route).environment(links.link(for: route.host))
            }
            .sheet(isPresented: $showingNewHost) {
                NewHostView { path = [.home($0)] }
            }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .sheet(item: $editingHost) { NewHostView(existing: $0) }
        }
        .onAppear {
            guard !openedOnLaunch else { return }
            openedOnLaunch = true
            if dataStore.hosts.count == 1 { path = [.home(dataStore.hosts[0])] }
        }
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .home(let host):
            if host.backend == .orca {
                BotListView(link: links.link(for: host))
            } else {
                PaneBoardView(link: links.link(for: host))
            }
        case .bot(let host, let id, let name, let chatIDs):
            BotChatView(link: links.link(for: host), botID: id, botName: name, knownChatIDs: chatIDs)
        case .chat(let host, let id, let title):
            ChatView(model: links.link(for: host).chat(id))
                .navigationTitle(title)
        case .board(let host):
            PaneBoardView(link: links.link(for: host))
        case .terminal(let host, let pane):
            PaneFocusView(link: links.link(for: host), pane: pane)
        }
    }

    private var hostList: some View {
        List {
            ForEach(dataStore.hosts) { host in
                Section {
                    NavigationLink(value: Route.home(host)) {
                        HStack(spacing: 12) {
                            Icon(Icons.computer, size: 20)
                                .foregroundStyle(.secondary)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(host.displayName).font(.headline)
                                Text("\(host.backend.displayLabel) on \(host.addresses.joined(separator: " or "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contextMenu {
                        Button("Edit") { editingHost = host }
                        Button("Delete", role: .destructive) { dataStore.deleteHost(host) }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { dataStore.deleteHost(host) }
                        Button("Edit") { editingHost = host }
                    }
                    ForEach(savedTerminals(host)) { session in
                        NavigationLink(value: savedRoute(host, session)) {
                            Text(session.displayName).font(.subheadline)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { dataStore.deleteSession(session) }
                        }
                    }
                }
            }
        }
    }

    /// Single-terminal shortcuts saved by earlier builds.
    private func savedTerminals(_ host: Host) -> [Session] {
        dataStore.sessions(for: host).filter { $0.mode == .pane && $0.cmuxSurfaceRef != nil }
    }

    private func savedRoute(_ host: Host, _ session: Session) -> Route {
        let target = RemoteTarget.inferred(from: session.cmuxSurfaceRef ?? "")
        return target.kind == .chat
            ? .chat(host, id: target.ref, title: session.displayName)
            : .terminal(host, RemotePane(target: target, title: session.displayName))
    }
}
