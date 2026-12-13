import Crypto
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOSSH

/// The key a Mac proves its identity with, as `ssh-ed25519 AAAA...`.
struct HostKey: Equatable, Hashable, Sendable {
    let text: String

    /// Same form as `ssh-keygen -l` prints, so the owner can compare them.
    var fingerprint: String {
        let blob = text.split(separator: " ").dropFirst().first.flatMap { Data(base64Encoded: String($0)) } ?? Data()
        let hash = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + hash.trimmingCharacters(in: ["="])
    }
}

/// An address answered with a key that is not the saved one. Nothing was
/// sent to it: the key is checked before the login.
struct HostKeyRejected: Error, Equatable {
    let address: String
    /// Nil when no key is saved for this Mac yet.
    let saved: HostKey?
    let offered: HostKey
}

/// One key per saved Mac, whichever address it was reached at. Kept in the
/// Keychain and only on this phone, outside the `Host` record and its sync.
struct HostKeyStore: Sendable {
    var load: @Sendable (UUID) throws -> HostKey?
    var save: @Sendable (HostKey, UUID) throws -> Void

    static let keychain = HostKeyStore(
        load: { id in
            // Only "no such item" means unknown. Any other failure must not
            // look like a Mac seen for the first time.
            do {
                return HostKey(text: String(decoding: try KeychainStore.load(account(id)), as: UTF8.self))
            } catch KeychainStore.Failure.missing {
                return nil
            }
        },
        save: { key, id in try KeychainStore.store(Data(key.text.utf8), as: account(id)) }
    )

    static func account(_ id: UUID) -> String { "host-key-\(id.uuidString)" }
}

/// Accepts the saved key. With none saved, the Mac's first address may
/// introduce one, as it could before keys were checked; the second may not,
/// because there is nothing to compare it with.
final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate, Sendable {
    private let address: String
    private let saved: HostKey?
    private let mayIntroduce: Bool
    private let accepted = NIOLockedValueBox<HostKey?>(nil)

    init(address: String, saved: HostKey?, mayIntroduce: Bool) {
        self.address = address
        self.saved = saved
        self.mayIntroduce = mayIntroduce
    }

    /// The key this connection was accepted with.
    var key: HostKey? { accepted.withLockedValue { $0 } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise promise: EventLoopPromise<Void>) {
        let offered = HostKey(text: String(openSSHPublicKey: hostKey))
        if offered == saved || (saved == nil && mayIntroduce) {
            accepted.withLockedValue { $0 = offered }
            promise.succeed(())
        } else {
            promise.fail(HostKeyRejected(address: address, saved: saved, offered: offered))
        }
    }
}
