import SwiftUI

/// The main screen: a host's Orca bots, like a messaging app's chat list.
/// Worktrees, terminals and other agents sit behind the toolbar button.
struct BotListView: View {
    let link: HostLink
    @State private var model: BotListModel

    init(link: HostLink) {
        self.link = link
        _model = State(initialValue: BotListModel(backend: link.orca))
    }

    var body: some View {
        Group {
            if model.hasLoaded {
                list
            } else if let error = model.error {
                ConnectionHelp(message: error) { Task { await model.refresh() } }
            } else {
                ProgressView("Connecting to \(link.host.displayName)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(link.host.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Route.board(link.host)) { Icon(Icons.folder) }
                .accessibilityLabel("Worktrees and terminals")
            }
        }
        .task { await model.poll() }
    }

    private var list: some View {
        List {
            if let error = model.error {
                IconLabel(error, Icons.warning)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            ForEach(model.bots) { bot in
                if bot.status == .unavailable {
                    BotRow(bot: bot)
                } else {
                    NavigationLink(value: Route.bot(link.host, name: bot.name, chatIDs: bot.chatIDs)) {
                        BotRow(bot: bot)
                    }
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 56 }
        }
        .listStyle(.plain)
        .refreshable { await model.refresh() }
        .overlay {
            if model.bots.isEmpty {
                ContentUnavailableView {
                    Label { Text("No bots") } icon: { Icon(Icons.chats, size: 44) }
                } description: {
                    Text("Create a bot in Orca on the Mac and it shows up here.")
                }
            }
        }
    }
}

private struct BotRow: View {
    let bot: BotSummary

    var body: some View {
        HStack(spacing: 12) {
            Avatar(name: bot.name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(bot.name)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let date = bot.updatedAt {
                        Text(MessageTime.label(date))
                            .monospacedDigit()
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StatusPill(status: bot.status, paused: bot.paused)
                }
            }
        }
        .padding(.vertical, 4)
        .opacity(bot.status == .unavailable ? 0.5 : 1)
        .accessibilityElement(children: .combine)
    }

    private var preview: String {
        if bot.status == .unavailable { return "No open chat. Start one in Orca on the Mac." }
        if bot.status == .needsPerson, bot.lastMessage == nil { return "Waiting for your answer" }
        if bot.status == .working, bot.lastMessage == nil { return "Working on your last message" }
        return bot.lastMessage ?? bot.specialty ?? "No messages yet"
    }
}

struct Avatar: View {
    let name: String
    var size: CGFloat = 44

    private static let colors: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .brown]

    var body: some View {
        // A stable sum, not Hasher: the colour must not change per launch.
        let seed = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        Circle()
            .fill(Self.colors[seed % Self.colors.count].gradient)
            .frame(width: size, height: size)
            .overlay {
                Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

struct StatusPill: View {
    let status: BotStatus
    var paused = false

    var body: some View {
        switch status {
        case .needsPerson: pill("Needs you", .orange)
        case .working:     pill("Working", .blue)
        case .idle, .unavailable:
            if paused { pill("Paused", .gray) }
        }
    }

    private func pill(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.25), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
    }
}

enum MessageTime {
    static func label(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "Yesterday" }
        if (2..<7).contains(days) { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// Shown when the first load fails.
struct ConnectionHelp: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Icon(Icons.warning, size: 40).foregroundStyle(.orange)
            Text("Cannot load from this Mac").font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 6) {
                Text("On the Mac, check that:").bold()
                Text("1. Remote Login is on (System Settings, General, Sharing)")
                Text("2. This phone's public key is in ~/.ssh/authorized_keys")
                Text("3. Orca is installed in Applications and open")
            }
            .font(.footnote)
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
            Button("Try again", action: retry).buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
