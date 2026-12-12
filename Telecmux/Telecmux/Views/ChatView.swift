import SwiftUI

/// A bot's conversation. Opens its Home Chat; a bot with several chats gets
/// a picker in the title.
struct BotChatView: View {
    let link: HostLink
    let botID: String
    let botName: String
    let knownChatIDs: [String]

    @State private var chats: [BotChat] = []
    @State private var selectedID: String?
    @State private var loadError: RemoteBackendError?

    var body: some View {
        Group {
            if let selectedID {
                ChatView(model: link.chat(selectedID)).id(selectedID)
            } else if let loadError {
                ConnectionHelp(error: loadError) { Task { await loadChats() } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(botName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Avatar(name: botName, picture: link.avatars.avatars[botID], size: 28)
                    Text(botName).font(.headline).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            let open = chats.filter { !$0.isClosed }
            if open.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Chat", selection: $selectedID) {
                            ForEach(open) { Text($0.displayTitle).tag($0.id as String?) }
                        }
                    } label: {
                        Icon(Icons.chats)
                    }
                    .accessibilityLabel("Switch chat")
                }
            }
        }
        .task {
            // With one chat there is nothing to choose, so do not wait.
            if selectedID == nil, knownChatIDs.count == 1 { selectedID = knownChatIDs[0] }
            await loadChats()
        }
    }

    private func loadChats() async {
        do {
            chats = try await link.orca.chats(ofBot: botName)
            loadError = nil
            if selectedID == nil { selectedID = BotChat.preferred(in: chats)?.id }
            if selectedID == nil { loadError = RemoteBackendError(message: "\(botName) has no open chat. Start one in Orca on the Mac.") }
        } catch is CancellationError {
        } catch {
            // Still reachable without the list: use the most recent chat.
            if selectedID == nil { selectedID = knownChatIDs.first }
            if selectedID == nil { loadError = .wrap(error) }
        }
    }
}

/// The message list and composer for one chat agent.
struct ChatView: View {
    @Bindable var model: ChatModel
    @Environment(VoiceInputCoordinator.self) private var voice
    @State private var showingVoice = false
    @State private var voiceText = ""
    @State private var atBottom = true
    @State private var contentHeight: CGFloat = 0
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.error {
                ErrorBanner(error: error)
                    .padding(8)
                    .background(.orange.opacity(0.12))
            }
            messages
            composer
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.poll() }
        .sheet(isPresented: $showingVoice) {
            VoiceInputModal(text: $voiceText) { text in Task { await model.send(text) } }
        }
        .onChange(of: voice.isShowingVoiceModal) { _, show in
            guard show else { return }
            voiceText = voice.transcribedText
            showingVoice = true
            voice.isShowingVoiceModal = false
        }
    }

    // MARK: - messages

    private var messages: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        historyHeader
                        ForEach(model.timeline.items) { item in
                            if case .question(let text, pending: true) = item.content {
                                // Replaced by the live card below once loaded.
                                if !hasLiveCards { WaitingCard(text: text, status: model.cards.status) }
                            } else {
                                ChatRow(item: item)
                            }
                        }
                        if case .ready(let cards) = model.cards.status {
                            ForEach(cards) { CardView(card: $0, model: model) }
                        }
                        if let notice = model.cards.notice {
                            IconLabel(notice, Icons.question)
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                        ForEach(model.timeline.pending) { PendingRow(message: $0, model: model) }
                        if model.isWorking { WorkingIndicator() }
                        Color.clear.frame(height: 1)
                        .id("bottom")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: ContentFrameKey.self, value: g.frame(in: .named("chat")))
                    })
                }
                .clipped()   // keep bubbles from showing through the title bar
                .coordinateSpace(name: "chat")
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onPreferenceChange(ContentFrameKey.self) { frame in
                    let grew = frame.height != contentHeight
                    contentHeight = frame.height
                    // Content growing under a reader at the end is not the
                    // reader scrolling away: stay with it.
                    if grew, atBottom {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    } else {
                        atBottom = frame.maxY < geo.size.height + 80
                    }
                }
                .onChange(of: model.timeline) { old, new in
                    // Sending always jumps to the end.
                    if new.pending.count > old.pending.count {
                        atBottom = true
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                .onChange(of: geo.size.height) { _, _ in
                    if atBottom { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !atBottom {
                        Button {
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        } label: {
                            Icon(Icons.arrowDown, size: 15)
                                .frame(width: 38, height: 38)
                                .background(.regularMaterial, in: Circle())
                        }
                        .accessibilityLabel("Jump to latest")
                        .padding(12)
                    }
                }
                .overlay {
                    if !model.hasLoaded, model.error == nil { ProgressView() }
                }
            }
        }
    }

    @ViewBuilder
    private var historyHeader: some View {
        if model.canLoadEarlier {
            Button("Load earlier messages") { Task { await model.loadEarlier() } }
                .font(.footnote)
                .frame(maxWidth: .infinity)
        } else if model.historyCutOff {
            Text("Older messages are only in Orca on the Mac")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    private var hasLiveCards: Bool {
        if case .ready = model.cards.status { true } else { false }
    }

    // MARK: - composer

    private var canSend: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button { voice.handleVoiceButton(settings: AppSettings.load()) } label: {
                Icon(Icons.microphone, size: 18)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Voice input")

            TextField("Message", text: $model.draft, axis: .vertical)
                .focused($composerFocused)
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 19))

            Button { send() } label: {
                Icon(Icons.send, size: 16)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(canSend ? Color.accentColor : Color(white: 0.25), in: Circle())
            }
            .disabled(!canSend)
            .accessibilityLabel("Send")
            .contextMenu {
                if canSend, model.isWorking {
                    Button("Send into the running turn") { send(steer: true) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send(steer: Bool = false) {
        let text = model.draft
        model.draft = ""
        Task { await model.send(text, steer: steer) }
    }
}

private struct ContentFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

// MARK: - rows

private struct ChatRow: View, Equatable {
    let item: ChatItem

    var body: some View {
        switch item.content {
        case .user(let text):
            UserBubble(text: text)
        case .assistant(let text):
            MarkdownView(text: text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 18))
                .padding(.trailing, 24)
        case .mail(let mail):
            Disclosure(glyph: Icons.mail, title: "Agent mail: \(mail.subject)") {
                Text(mail.body)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, 18)
            }
        case .tools(let calls):
            ToolActivity(calls: calls)
        case .question(let text, _):
            AnsweredQuestion(text: text)
        case .error(let text):
            IconLabel(text, Icons.warning)
                .font(.footnote)
                .foregroundStyle(.orange)
                .padding(.vertical, 2)
        case .note(let text):
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct UserBubble: View {
    let text: String

    var body: some View {
        Text(verbatim: text)   // what was typed, not Markdown
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .foregroundStyle(.white)
            .background(Color(red: 0.10, green: 0.38, blue: 0.85), in: RoundedRectangle(cornerRadius: 18))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
    }
}

/// Tool calls folded to one line; tap to list them.
private struct ToolActivity: View {
    let calls: [ChatItem.ToolCall]

    private var summary: String {
        let failed = calls.filter { $0.state == "failed" }.count
        let base = calls.count == 1 ? "Used \(calls[0].name)" : "\(calls.count) steps"
        return failed == 0 ? base : "\(base), \(failed) failed"
    }

    var body: some View {
        Disclosure(glyph: Icons.tools, title: summary) {
            ForEach(Array(calls.enumerated()), id: \.offset) { _, call in
                Text("\(call.name) \(call.state)")
                    .font(.caption.monospaced())
                    .foregroundStyle(call.state == "failed" ? Color.orange : .secondary)
                    .padding(.leading, 18)
            }
        }
    }
}

/// A quiet one-line row that opens on tap, for what is not conversation.
private struct Disclosure<Content: View>: View {
    let glyph: String
    let title: String
    @ViewBuilder let content: Content
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                HStack(spacing: 6) {
                    Icon(glyph, size: 11)
                    Text(title).lineLimit(1)
                    Icon(expanded ? Icons.chevronDown : Icons.chevronRight, size: 9)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded { content }
        }
        .padding(.leading, 6)
    }
}

private struct AnsweredQuestion: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Icon(Icons.question, size: 15).foregroundStyle(.secondary)
                Text("Question").font(.subheadline.weight(.semibold))
            }
            MarkdownView(text: text)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 18))
        .padding(.trailing, 24)
    }
}

/// A pending question that cannot be answered here, or not yet.
private struct WaitingCard: View {
    let text: String
    let status: CardDesk.Status

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Icon(Icons.question, size: 15).foregroundStyle(.orange)
                Text("Waiting for your answer").font(.subheadline.weight(.semibold))
            }
            MarkdownView(text: text)
            if case .unavailable(let reason) = status {
                Text("Answer this one in Orca on the Mac. Messages sent from here wait until it is answered.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(reason).font(.caption2).foregroundStyle(.tertiary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct PendingRow: View {
    let message: PendingMessage
    let model: ChatModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            UserBubble(text: message.text).opacity(0.75)
            HStack(spacing: 10) {
                Text(caption)
                    .foregroundStyle(needsAction ? Color.orange : .secondary)
                if needsAction {
                    Button("Edit") { model.reclaim(message) }
                    Button("Dismiss") { model.dismiss(message) }
                }
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var needsAction: Bool {
        switch message.state {
        case .failed, .unknown: true
        default: false
        }
    }

    private var caption: String {
        switch message.state {
        case .sending:   "Sending"
        case .submitted: "Sent"
        case .queued:    model.pendingQuestion ? "Queued until the question is answered" : "Queued behind the current turn"
        case .failed(let reason): "Not sent: \(reason)"
        case .unknown:   "Connection lost. It may have arrived; check before sending again."
        }
    }
}

private struct WorkingIndicator: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.4) % 3
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 7, height: 7)
                        .opacity(i == step ? 1 : 0.35)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement()
        .accessibilityLabel("Working")
    }
}

// MARK: - Markdown

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let t):
            Text(MarkdownBlock.inline(t))
        case .heading(let level, let t):
            Text(MarkdownBlock.inline(t))
                .font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
                .padding(.top, 2)
        case .listItem(let marker, let indent, let t):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Text(MarkdownBlock.inline(t))
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .quote(let t):
            Text(MarkdownBlock.inline(t))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(.secondary).frame(width: 3) }
        case .code(_, let t):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(t).font(.footnote.monospaced()).padding(10)
            }
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        case .table(let header, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow { cells(header).bold() }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow { cells(row) }
                    }
                }
                .font(.footnote)
                .padding(10)
            }
            .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        case .rule:
            Divider()
        }
    }

    private func cells(_ row: [String]) -> some View {
        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
            Text(MarkdownBlock.inline(cell)).frame(maxWidth: 220, alignment: .leading)
        }
    }
}
