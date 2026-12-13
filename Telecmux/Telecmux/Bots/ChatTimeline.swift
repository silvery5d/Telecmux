import Foundation

/// A message shown before Orca's history contains it.
struct PendingMessage: Identifiable, Equatable {
    enum State: Equatable {
        case sending
        case submitted
        case queued
        /// Orca refused it: certainly not sent.
        case failed(String)
        /// The reply was lost: it may or may not have arrived.
        case unknown
    }
    let id: UUID
    let text: String
    /// Absolute index the history had reached when this was sent.
    let sentAt: Int
    var state: State = .sending
}

/// One row of the chat screen.
struct ChatItem: Identifiable, Equatable {
    enum Content: Equatable {
        case user(String)
        case assistant(String)
        case mail(AgentMail)
        /// Consecutive tool calls, folded into one line.
        case tools([ToolCall])
        case question(String, pending: Bool)
        case error(String)
        case note(String)
    }
    struct ToolCall: Equatable {
        let name: String
        let state: String
    }
    let id: Int
    let content: Content
}

/// Turns successive history windows into rows with stable identity, and
/// retires pending messages once they show up in the history.
///
/// `agent read` returns the newest N entries without ids, so the window
/// slides. Each refresh is aligned with the previous one by content to work
/// out how far it moved.
struct ChatTimeline: Equatable {
    private(set) var entries: [ChatEntry] = []
    /// Absolute index of `entries[0]`.
    private(set) var base = 0
    private(set) var items: [ChatItem] = []
    private(set) var pending: [PendingMessage] = []
    /// Absolute indices of history entries that already retired a message.
    private var claimed: Set<Int> = []

    var endIndex: Int { base + entries.count }

    mutating func update(_ new: [ChatEntry]) {
        if new != entries {
            base += Self.shift(from: entries, to: new)
            entries = new
            items = Self.group(new, base: base)
        }
        retirePending()
    }

    mutating func addPending(_ text: String) -> UUID {
        let p = PendingMessage(id: UUID(), text: text, sentAt: endIndex)
        pending.append(p)
        return p.id
    }

    mutating func setPending(_ id: UUID, _ state: PendingMessage.State) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[i].state = state
    }

    mutating func removePending(_ id: UUID) { pending.removeAll { $0.id == id } }

    /// Each history entry can retire one pending message, so sending the
    /// same text twice keeps the second bubble until it arrives too.
    private mutating func retirePending() {
        for p in pending {
            let match = entries.indices.first { i in
                guard base + i >= p.sentAt, !claimed.contains(base + i),
                      case .user(let text) = entries[i] else { return false }
                return Self.normalize(text) == Self.normalize(p.text)
            }
            if let match {
                claimed.insert(base + match)
                removePending(p.id)
            }
        }
    }

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How far the window start moved: positive when older entries fell off,
    /// negative when the window was widened to include older ones.
    static func shift(from old: [ChatEntry], to new: [ChatEntry]) -> Int {
        guard !old.isEmpty, !new.isEmpty else { return old.count }
        func matches(_ d: Int) -> Bool {
            let lo = max(0, d), hi = min(old.count, new.count + d)
            return lo < hi && (lo..<hi).allSatisfy { sameEntry(old[$0], new[$0 - d]) }
        }
        for d in 0..<old.count where matches(d) { return d }
        for d in 1..<max(new.count, 2) where matches(-d) { return -d }
        return old.count
    }

    /// Same entry at two moments: text may have grown, a tool may have
    /// finished, a question may have been answered.
    private static func sameEntry(_ a: ChatEntry, _ b: ChatEntry) -> Bool {
        switch (a, b) {
        case (.user(let x), .user(let y)):           x == y
        case (.assistant(let x), .assistant(let y)): y.hasPrefix(x)
        case (.mail(let x), .mail(let y)):           x == y
        case (.tool(let x, _), .tool(let y, _)):     x == y
        case (.question(let x, _), .question(let y, _)): x == y
        case (.error(let x), .error(let y)):         x == y
        case (.note(let x), .note(let y)):           x == y
        default: false
        }
    }

    static func group(_ entries: [ChatEntry], base: Int = 0) -> [ChatItem] {
        var out: [ChatItem] = []
        for (i, e) in entries.enumerated() {
            let content: ChatItem.Content
            switch e {
            case .tool(let name, let state):
                let call = ChatItem.ToolCall(name: name, state: state)
                if let last = out.last, case .tools(let calls) = last.content {
                    out[out.count - 1] = ChatItem(id: last.id, content: .tools(calls + [call]))
                    continue
                }
                content = .tools([call])
            case .user(let t):      content = .user(t)
            case .assistant(let t): content = .assistant(t)
            case .mail(let m):      content = .mail(m)
            case .question(let t, let p): content = .question(t, pending: p)
            case .error(let t):     content = .error(t)
            case .note(let t):      content = .note(t)
            }
            out.append(ChatItem(id: base + i, content: content))
        }
        return out
    }
}
