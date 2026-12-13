import Foundation
import Citadel
import Crypto
import NIOCore
import NIOPosix
import NIOSSH
import os

private let logger = Logger(subsystem: "com.telecmux.teleorca", category: "SSH")

/// Owns one SSH session to a host and runs short commands on it. No PTY.
/// `HostLink` decides when to connect and reconnect.
@MainActor
final class SSHConnectionManager {
    /// Connecting and logging in to one address. Also the limit while away
    /// from home, where a LAN address mostly just stays silent.
    nonisolated static let connectTimeout: TimeAmount = .seconds(10)
    /// How long the first address is tried alone before the second joins.
    nonisolated static let headStart: Duration = .seconds(1)

    struct Connected {
        let address: String
        /// Other addresses that answered with a different key. They were
        /// not used, but the owner should know.
        let rejected: [HostKeyRejected]
    }

    private struct Session {
        let client: SSHClient
        let group: MultiThreadedEventLoopGroup
        let hostKey: HostKey?
    }

    private var session: Session?
    private let hostKeys: HostKeyStore
    private let loadKey: @MainActor (Host) throws -> Data

    init(hostKeys: HostKeyStore = .keychain,
         loadKey: @escaping @MainActor (Host) throws -> Data = SSHConnectionManager.loadKeyBytes) {
        self.hostKeys = hostKeys
        self.loadKey = loadKey
    }

    /// False once either side closed the connection. A dead network does not
    /// show here.
    var isAlive: Bool { session?.client.isConnected ?? false }

    /// Logs in at whichever of the host's addresses answers with the Mac's
    /// key. Throws a `ConnectionProblem`, or `CancellationError`.
    func connect(to host: Host) async throws -> Connected {
        disconnect()
        let addresses = host.addresses
        do {
            let saved = try hostKeys.load(host.id)
            // One each: an auth method is used up by a login attempt.
            let auths = try addresses.map { _ in try buildAuthMethod(for: host) }
            let race = AddressRace<Session>(addresses.count) { index in
                try await Self.open(addresses[index], port: host.port, auth: auths[index],
                                    check: HostKeyCheck(address: addresses[index], saved: saved,
                                                        mayIntroduce: index == 0))
            } discard: { Self.close($0) }
            let (index, opened) = try await race.run(headStart: Self.headStart)
            if Task.isCancelled { Self.close(opened); throw CancellationError() }
            if saved == nil, let key = opened.hostKey {
                do { try hostKeys.save(key, host.id) } catch { Self.close(opened); throw error }
            }
            session = opened
            return Connected(address: addresses[index],
                             rejected: race.earlierFailures.compactMap { $0 as? HostKeyRejected }
                                .filter { $0.offered != opened.hostKey })
        } catch let error as CancellationError {
            throw error
        } catch let failed as AddressRace<Session>.AllFailed {
            logger.error("connect failed: \(String(describing: failed.errors))")
            throw ConnectionProblem(attempts: Array(zip(addresses, failed.errors)), port: host.port)
        } catch {
            logger.error("connect failed: \(String(describing: error))")
            throw ConnectionProblem(error, host: host.hostname, port: host.port)
        }
    }

    /// From now on this is the Mac's key. Only for a tap by the owner.
    func trust(_ key: HostKey, for host: Host) throws {
        try hostKeys.save(key, host.id)
    }

    /// Runs a one-shot command and returns its stdout.
    func exec(_ command: String) async throws -> String {
        guard let client = session?.client else { throw Failure.notReady }
        let buffer = try await client.executeCommand(command)
        // Citadel ends the output normally when the connection is cut, so a
        // half answer would pass for a whole one.
        guard client.isConnected else { throw ChannelError.eof }
        return buffer.getString(at: buffer.readerIndex, length: buffer.readableBytes) ?? ""
    }

    func disconnect() {
        if let session { Self.close(session) }
        session = nil
    }

    /// Every connection gets its own event loop. Citadel leaves the socket
    /// open when a login fails, and shutting the loop down closes it.
    private static func open(_ address: String, port: Int, auth: SSHAuthenticationMethod,
                             check: HostKeyCheck) async throws -> Session {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        do {
            let client = try await SSHClient.connect(
                host: address,
                port: port,
                authenticationMethod: auth,
                hostKeyValidator: .custom(check),
                reconnect: .never,
                group: group,
                connectTimeout: connectTimeout
            )
            return Session(client: client, group: group, hostKey: check.key)
        } catch {
            // After a timeout a name lookup may still be running, and NIO
            // traps when its answer finds the loop gone.
            let delay: Int64
            if case ChannelError.connectTimeout = error { delay = 120 } else { delay = 0 }
            group.next().scheduleTask(in: .seconds(delay)) { group.shutdownGracefully { _ in } }
            throw error
        }
    }

    private static func close(_ session: Session) {
        Task {
            try? await session.client.close()
            // Commands that were running still unwind on this loop.
            try? await Task.sleep(for: .seconds(20))
            session.group.shutdownGracefully { _ in }
        }
    }

    // MARK: - auth

    private func buildAuthMethod(for host: Host) throws -> SSHAuthenticationMethod {
        guard !host.privateKeyRef.isEmpty else { throw Failure.noKeyConfigured }
        let blob = try loadKey(host)
        guard let pem = String(data: blob, encoding: .utf8) else { throw Failure.keyNotUTF8 }

        switch SSHKeyFormat.detect(in: pem) {
        case .opensshEd25519:
            let seed = try OpenSSHEd25519Parser.parseSeed(pem: pem)
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            return .ed25519(username: host.username, privateKey: key)
        case .rsa:
            let key = try Insecure.RSA.PrivateKey(sshRsa: pem)
            return .rsa(username: host.username, privateKey: key)
        case .unknown:
            throw Failure.unsupportedKeyFormat
        }
    }

    static func loadKeyBytes(for host: Host) throws -> Data {
        if KeychainStore.contains(host.privateKeyRef) {
            return try KeychainStore.load(host.privateKeyRef)
        }
        // Developer escape hatch: a plain file at Documents/dev-ssh-key so a
        // dev build can load a key without going through the Keychain UI.
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let devFile = docs.appendingPathComponent("dev-ssh-key")
        if FileManager.default.fileExists(atPath: devFile.path) {
            return try Data(contentsOf: devFile)
        }
        throw Failure.noKeyConfigured
    }
}

// MARK: - errors

extension SSHConnectionManager {
    enum Failure: LocalizedError {
        case noKeyConfigured
        case keyNotUTF8
        case unsupportedKeyFormat
        case notReady

        var errorDescription: String? {
            switch self {
            case .noKeyConfigured:     "No SSH key set for this host"
            case .keyNotUTF8:          "Stored key is not valid UTF-8"
            case .unsupportedKeyFormat: "Key format not supported (need OpenSSH ed25519 or RSA)"
            case .notReady:            "SSH session is not connected"
            }
        }
    }
}

// MARK: - key format detection

/// What kind of PEM blob we're holding.
enum SSHKeyFormat {
    case opensshEd25519
    case rsa
    case unknown

    /// Heuristic based on the BEGIN line of the PEM blob.
    static func detect(in pem: String) -> SSHKeyFormat {
        if pem.contains("BEGIN OPENSSH PRIVATE KEY") { return .opensshEd25519 }
        if pem.contains("BEGIN RSA PRIVATE KEY")     { return .rsa }
        return .unknown
    }
}

// MARK: - OpenSSH ed25519 seed extractor

/// Pulls the 32-byte ed25519 seed out of an unencrypted OpenSSH-format
/// private key blob.
///
/// OpenSSH key format reference:
/// https://github.com/openssh/openssh-portable/blob/master/PROTOCOL.key
///
/// Wire layout (everything length-prefixed by big-endian uint32):
///   magic            = "openssh-key-v1\0"
///   ciphername       = "none"  (we require unencrypted keys)
///   kdfname          = "none"
///   kdfoptions       = "" (empty string)
///   numkeys          = 1
///   public-key-blob
///   private-key-blob:
///       checkint1        (uint32)
///       checkint2        (uint32, equal to checkint1)
///       keytype          = "ssh-ed25519"
///       public-key-bytes (32 bytes, length-prefixed)
///       private-key-bytes (64 bytes, length-prefixed; first 32 = seed)
///       comment
///       padding to 8-byte alignment
enum OpenSSHEd25519Parser {

    enum ParseError: LocalizedError {
        case base64Decode
        case missingMagic
        case truncated
        case encryptedKey
        case notEd25519

        var errorDescription: String? {
            switch self {
            case .base64Decode: "Could not base64-decode the OpenSSH blob"
            case .missingMagic: "Blob does not start with the OpenSSH magic header"
            case .truncated:    "OpenSSH blob ended before expected data"
            case .encryptedKey: "Encrypted OpenSSH keys are not supported — re-export without a passphrase"
            case .notEd25519:   "Inner key type is not ssh-ed25519"
            }
        }
    }

    /// Returns the 32-byte seed suitable for `Curve25519.Signing.PrivateKey`.
    static func parseSeed(pem: String) throws -> Data {
        let bytes = try base64Body(of: pem)
        var reader = ByteReader(bytes)

        try reader.expectMagic("openssh-key-v1\0".data(using: .utf8)!)

        let cipher = try reader.lengthPrefixedString()
        let kdf    = try reader.lengthPrefixedString()
        _ = try reader.lengthPrefixedString() // kdfoptions
        guard cipher == "none", kdf == "none" else { throw ParseError.encryptedKey }

        guard try reader.uint32() == 1 else { throw ParseError.truncated } // numkeys
        _ = try reader.lengthPrefixedBytes() // public-key blob (skipped)
        let priv = try reader.lengthPrefixedBytes()

        var inner = ByteReader(Array(priv))
        _ = try inner.uint32() // checkint1
        _ = try inner.uint32() // checkint2 (assumed equal)

        let keyType = try inner.lengthPrefixedString()
        guard keyType == "ssh-ed25519" else { throw ParseError.notEd25519 }

        _ = try inner.lengthPrefixedBytes() // inner-pub (32 bytes)
        let privBlob = try inner.lengthPrefixedBytes() // 64 bytes
        guard privBlob.count >= 32 else { throw ParseError.truncated }

        return Data(privBlob.prefix(32))
    }

    /// Strip PEM header/footer, base64-decode the body.
    private static func base64Body(of pem: String) throws -> [UInt8] {
        let body = pem
            .split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("-----") }
            .joined()
        guard let data = Data(base64Encoded: body) else { throw ParseError.base64Decode }
        return Array(data)
    }
}

// MARK: - byte cursor helper

/// Forward-only reader over a byte array. Throws `truncated` when callers
/// ask for more than what's left.
private struct ByteReader {
    private let bytes: [UInt8]
    private var index: Int = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func uint32() throws -> UInt32 {
        guard index + 4 <= bytes.count else { throw OpenSSHEd25519Parser.ParseError.truncated }
        let v: UInt32 =
            (UInt32(bytes[index    ]) << 24) |
            (UInt32(bytes[index + 1]) << 16) |
            (UInt32(bytes[index + 2]) <<  8) |
             UInt32(bytes[index + 3])
        index += 4
        return v
    }

    mutating func lengthPrefixedBytes() throws -> [UInt8] {
        let n = Int(try uint32())
        guard index + n <= bytes.count else { throw OpenSSHEd25519Parser.ParseError.truncated }
        let slice = Array(bytes[index ..< (index + n)])
        index += n
        return slice
    }

    mutating func lengthPrefixedString() throws -> String {
        let raw = try lengthPrefixedBytes()
        return String(decoding: raw, as: UTF8.self)
    }

    /// Advance past `magic` if the bytes at the cursor match. Throws
    /// `missingMagic` on mismatch and `truncated` if there aren't enough
    /// bytes left to compare.
    mutating func expectMagic(_ magic: Data) throws {
        guard index + magic.count <= bytes.count else {
            throw OpenSSHEd25519Parser.ParseError.truncated
        }
        for (i, byte) in magic.enumerated() where bytes[index + i] != byte {
            throw OpenSSHEd25519Parser.ParseError.missingMagic
        }
        index += magic.count
    }
}
