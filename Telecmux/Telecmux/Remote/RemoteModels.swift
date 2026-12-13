import Foundation

/// Which Mac-side app a host is driven through. TeleOrca defaults to Orca;
/// the cmux path is kept compiling and selectable per host.
enum BackendKind: String, Codable, CaseIterable, Hashable {
    case orca
    case cmux

    var displayLabel: String {
        switch self {
        case .orca: "Orca"
        case .cmux: "cmux"
        }
    }
}

/// What a pane-level target is. cmux only has terminals (surfaces); Orca has
/// terminals (`term_...` handles) and chat agents (`orca_session_id:...`).
enum RemoteTargetKind: String, Codable, Hashable {
    case terminal
    case chat
}

/// The thing a read / send call is addressed to.
struct RemoteTarget: Hashable, Codable {
    let kind: RemoteTargetKind
    let ref: String

    static let chatPrefix = "orca_session_id:"

    static func terminal(_ ref: String) -> RemoteTarget { .init(kind: .terminal, ref: ref) }
    static func chat(_ ref: String) -> RemoteTarget {
        .init(kind: .chat, ref: ref.hasPrefix(chatPrefix) ? ref : chatPrefix + ref)
    }

    /// Infer the kind from a saved ref string (Session.cmuxSurfaceRef).
    static func inferred(from ref: String) -> RemoteTarget {
        ref.hasPrefix(chatPrefix) ? .chat(ref) : .terminal(ref)
    }
}

/// A top-level grouping: a cmux workspace or an Orca worktree.
struct RemoteWorkspace: Identifiable, Hashable {
    let id: String
    let title: String
    var subtitle: String? = nil
    var pinned: Bool = false
    var index: Int = 0
    /// Something in this workspace wants the user (blocked / waiting agent).
    var needsAttention: Bool = false
    /// Agent busy right now.
    var isWorking: Bool = false
    /// Terminals + chats, when the backend knows it without a second call.
    var itemCount: Int? = nil

    var displayLabel: String { title.isEmpty ? id : title }
}

/// One readable / writable target inside a workspace.
struct RemotePane: Identifiable, Hashable {
    let target: RemoteTarget
    let title: String
    var subtitle: String? = nil
    var index: Int = 0
    var focused: Bool = false
    var columns: Int? = nil
    /// Agent state if known: working / blocked / waiting / done.
    var status: String? = nil
    var writable: Bool = true
    /// cmux only: the pane's surfaces, used to correlate notifications.
    var surfaceRefs: [String] = []

    var id: String { target.ref }
    var isChat: Bool { target.kind == .chat }
}

/// "Someone is waiting on you": a cmux notification or an Orca agent in a
/// blocked / waiting state.
struct RemoteAttention: Identifiable, Hashable {
    let id: String
    var title: String
    var subtitle: String? = nil
    var body: String? = nil
    var isRead: Bool = false
    var target: RemoteTarget? = nil
    var workspaceID: String? = nil
}

/// Everything the board view shows, fetched in one go.
struct RemoteBoard {
    var workspaces: [RemoteWorkspace]
    var selectedWorkspaceID: String?
    var panes: [RemotePane]
    var attention: [RemoteAttention]
}
