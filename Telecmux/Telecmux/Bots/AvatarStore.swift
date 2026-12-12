import Observation
import UIKit

struct BotAvatar: Equatable {
    let image: UIImage
    /// Tile colour behind a mascot; an uploaded picture fills the tile.
    let background: UIColor?
}

/// Bot pictures of one Mac. They come from the Mac at run time and are kept
/// in the phone's cache folder; the app ships none of Orca's art.
@MainActor
@Observable
final class AvatarStore {
    private struct Saved: Codable, Equatable {
        let key: String
        let mascot: Bool
        var color: String?
    }

    private(set) var avatars: [String: BotAvatar] = [:]

    @ObservationIgnored private var index: [String: Saved] = [:]
    @ObservationIgnored private var lastRefresh: Date?
    private let folder: URL
    private var indexFile: URL { folder.appendingPathComponent("index.json") }

    /// Orca's own tile colour for a mascot without one.
    static let defaultTile = "#b3dbf4"

    init(hostID: UUID, root: URL? = nil) {
        let root = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        folder = root.appendingPathComponent("avatars/\(hostID.uuidString)")
        guard let data = try? Data(contentsOf: indexFile),
              let saved = try? JSONDecoder().decode([String: Saved].self, from: data) else { return }
        for (id, entry) in saved {
            guard let bytes = try? Data(contentsOf: file(entry.key)), let avatar = Self.make(bytes, entry) else { continue }
            index[id] = entry
            avatars[id] = avatar
        }
    }

    /// At most every two minutes, unless forced. A failure keeps what is
    /// there: a missing picture is not worth an error message.
    func refresh(force: Bool = false, fetch: ([String: String]) async throws -> [OrcaAvatarList.Entry]) async {
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < 120 { return }
        guard let entries = try? await fetch(index.mapValues(\.key)) else { return }
        lastRefresh = Date()
        apply(entries)
    }

    func apply(_ entries: [OrcaAvatarList.Entry]) {
        var newIndex: [String: Saved] = [:], newAvatars: [String: BotAvatar] = [:]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for e in entries {
            let saved = Saved(key: e.key, mascot: e.mascot, color: e.color)
            if let bytes = e.image.flatMap({ Data(base64Encoded: $0) }), let avatar = Self.make(bytes, saved) {
                try? bytes.write(to: file(e.key), options: .atomic)
                newIndex[e.id] = saved
                newAvatars[e.id] = avatar
            } else if index[e.id]?.key == e.key, let old = avatars[e.id] {
                // Same picture, maybe on a new tile colour.
                newIndex[e.id] = saved
                newAvatars[e.id] = BotAvatar(image: old.image, background: Self.tile(saved))
            }
        }
        let dropped = Set(index.values.map(\.key)).subtracting(newIndex.values.map(\.key))
        for key in dropped { try? FileManager.default.removeItem(at: file(key)) }
        if newIndex != index { try? JSONEncoder().encode(newIndex).write(to: indexFile, options: .atomic) }
        index = newIndex
        if newAvatars != avatars { avatars = newAvatars }
    }

    private func file(_ key: String) -> URL {
        // Keys are hex; anything else must not become a path.
        folder.appendingPathComponent(key.filter(\.isHexDigit) + ".img")
    }

    private static func make(_ bytes: Data, _ saved: Saved) -> BotAvatar? {
        guard let image = UIImage(data: bytes) else { return nil }
        return BotAvatar(image: image.preparingThumbnail(of: CGSize(width: 180, height: 180)) ?? image,
                         background: tile(saved))
    }

    private static func tile(_ saved: Saved) -> UIColor? {
        saved.mascot ? color(saved.color ?? defaultTile) ?? color(defaultTile) : nil
    }

    static func color(_ hex: String) -> UIColor? {
        guard hex.count == 7, hex.first == "#", let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
