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
                ConnectionHelp(error: error) { Task { await model.refresh() } }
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
        .task {
            while !Task.isCancelled {
                await link.avatars.refresh(fetch: link.orca.avatars)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var list: some View {
        List {
            if let error = model.error {
                ErrorBanner(error: error)
            }
            ForEach(link.rejected, id: \.address) { RejectedKeyNote(rejected: $0) }
            ForEach(model.bots) { bot in
                if bot.status == .unavailable {
                    BotRow(bot: bot, picture: link.avatars.avatars[bot.id])
                } else {
                    NavigationLink(value: Route.bot(link.host, id: bot.id, name: bot.name, chatIDs: bot.chatIDs)) {
                        BotRow(bot: bot, picture: link.avatars.avatars[bot.id])
                    }
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 56 }
            if link.host.addresses.count > 1, let address = link.address {
                Text("Connected through \(address)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .refreshable {
            await model.refresh()
            await link.avatars.refresh(force: true, fetch: link.orca.avatars)
        }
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
    let picture: BotAvatar?

    var body: some View {
        HStack(spacing: 12) {
            Avatar(name: bot.name, picture: picture)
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

/// A bot's picture from Orca, or its initial until there is one.
struct Avatar: View {
    let name: String
    var picture: BotAvatar?
    var size: CGFloat = 44

    private static let colors: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .brown]

    var body: some View {
        Group {
            if let picture {
                Image(uiImage: picture.image)
                    .resizable()
                    .scaledToFill()
                    .background(picture.background.map(Color.init(uiColor:)) ?? .clear)
            } else {
                // A stable sum, not Hasher: the colour must not change per launch.
                let seed = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
                Rectangle()
                    .fill(Self.colors[seed % Self.colors.count].gradient)
                    .overlay {
                        Text(name.prefix(1).uppercased())
                            .font(.system(size: size * 0.42, weight: .semibold))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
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
