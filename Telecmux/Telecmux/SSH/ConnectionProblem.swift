import Citadel
import Foundation
import NIOCore
import NIOPosix

/// A failed connection in words the owner can act on: what happened, what to
/// try, and the original error for small print.
struct ConnectionProblem: LocalizedError, Equatable {
    enum Kind: Equatable {
        case reset, refused, timeout, noRoute, nameNotFound, wrongKey, noKey, badKey, other
        /// Two addresses, and neither led to the Mac.
        case noneAnswered
        /// The address has a different key than the one saved for this Mac.
        case changedKey
        /// No key is saved yet and only the second address answered.
        case unknownKey
        /// TeleOrca closed the connection itself, for example because the network changed.
        case interrupted
    }

    let kind: Kind
    let cause: String
    private(set) var nextStep: String
    let technical: String
    /// Set for `changedKey` and `unknownKey`: what the owner may decide to trust.
    var hostKey: HostKeyRejected? = nil

    var errorDescription: String? { cause }

    init(_ error: Error, host: String, port: Int) {
        self.init(kind: Self.kind(of: error), host: host, port: port, technical: Self.describe(error))
        hostKey = error as? HostKeyRejected
    }

    /// Every address of one Mac failed. An address that answered tells more
    /// than one that stayed silent, and a wrong key tells most.
    init(attempts: [(address: String, error: Error)], port: Int) {
        let kinds = attempts.map { Self.kind(of: $0.error) }
        let telling = [.changedKey, .wrongKey, .unknownKey].lazy.compactMap { kinds.firstIndex(of: $0) }.first
        if let index = telling ?? (attempts.count == 1 ? 0 : nil) {
            self.init(attempts[index].error, host: attempts[index].address, port: port)
            return
        }
        let lines = zip(attempts, kinds).map { "\($0.address): \(Self.short($1) ?? Self.describe($0.error))" }
        self.init(kind: .noneAnswered, host: attempts[0].address, port: port, technical: lines.joined(separator: "\n"))
        for (attempt, kind) in zip(attempts, kinds) {
            if kind == .refused { nextStep += " \(attempt.address) refused SSH on port \(port): check that Remote Login is on." }
            if kind == .reset { nextStep += " \(attempt.address) cut the connection off: a VPN or proxy app may be in the way." }
        }
    }

    private static func short(_ kind: Kind) -> String? {
        switch kind {
        case .reset: "connection cut off"
        case .refused: "refused"
        case .timeout: "no answer"
        case .noRoute: "cannot be reached"
        case .nameNotFound: "name not found"
        default: nil
        }
    }

    init(kind: Kind, host: String, port: Int, technical: String) {
        self.kind = kind
        self.technical = technical
        switch kind {
        case .reset:
            cause = "The connection to \(host) was cut off"
            nextStep = "A VPN or proxy app on the phone or the Mac often does this. Let it connect to \(host) directly, or switch it off, then try again."
        case .refused:
            cause = "\(host) does not accept SSH on port \(port)"
            nextStep = "On the Mac, turn on Remote Login in System Settings, General, Sharing. Check the port if you changed it."
        case .timeout:
            cause = "\(host) did not answer"
            nextStep = "Check that the Mac is awake and that the phone is on the same Wi-Fi. Away from home it needs the Mac's Tailscale address saved as its second address, and Tailscale on at both ends."
        case .noRoute:
            cause = "The phone cannot reach \(host)"
            nextStep = "In the phone's Settings, Privacy & Security, Local Network, allow TeleOrca. Then check that both are on the same Wi-Fi."
        case .nameNotFound:
            cause = "The name \(host) was not found"
            nextStep = host.hasSuffix(".local")
                ? "Names ending in .local work only on the Mac's own Wi-Fi, and only if Local Network is allowed for TeleOrca in the phone's Settings. Try the Mac's IP address."
                : "Check the spelling of the hostname, or use the Mac's IP address."
        case .wrongKey:
            cause = "The Mac did not accept this user name and key"
            nextStep = "Check the user name. The key's public half must be a line in ~/.ssh/authorized_keys on the Mac."
        case .noKey:
            cause = "No SSH key is saved for this Mac"
            nextStep = "Edit the Mac in TeleOrca and paste a private key."
        case .badKey:
            cause = "The saved SSH key cannot be used"
            nextStep = "Paste an OpenSSH ed25519 or RSA private key without a passphrase, from the BEGIN line to the END line."
        case .changedKey:
            cause = "\(host) answered with a different key than this Mac"
            nextStep = "TeleOrca did not log in there. Away from home, your home address can belong to someone else's computer: turn on Tailscale and try again. Trust the new key only if you know why it changed, for example after reinstalling macOS."
        case .unknownKey:
            cause = "TeleOrca has not seen this Mac's key yet"
            nextStep = "Connect once at home, then the second address works too. Or compare the key below with the Mac: run ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub there."
        case .interrupted:
            cause = "The connection to \(host) was interrupted"
            nextStep = "TeleOrca connects again by itself."
        case .noneAnswered:
            cause = "Neither address of this Mac answered"
            nextStep = "At home: check that the Mac is awake and the phone is on the same Wi-Fi. Away from home: Tailscale may be off on the phone or on the Mac. Open it on both and check that it says connected."
        case .other:
            cause = "Could not connect to \(host)"
            nextStep = "Check that Remote Login is on and the Mac is reachable, then try again."
        }
    }

    static func kind(of error: Error) -> Kind {
        switch error {
        case let e as ConnectionProblem:
            return e.kind
        case let e as HostKeyRejected:
            return e.saved == nil ? .unknownKey : .changedKey
        case let e as IOError:
            return kind(errno: e.errnoCode)
        case let e as NIOConnectionError:
            if e.connectionErrors.isEmpty { return .nameNotFound }
            // Several addresses may have failed in different ways; report the
            // one that got furthest.
            let kinds = e.connectionErrors.map { kind(of: $0.error) }
            return [.reset, .refused, .noRoute, .timeout].first(where: kinds.contains) ?? .other
        case ChannelError.connectTimeout:
            return .timeout
        case ChannelError.eof, ChannelError.ioOnClosedChannel, ChannelError.alreadyClosed,
             ChannelError.inputClosed, ChannelError.outputClosed:
            return .reset
        case is AuthenticationFailed, SSHClientError.allAuthenticationOptionsFailed,
             SSHClientError.unsupportedPrivateKeyAuthentication:
            return .wrongKey
        case SSHConnectionManager.Failure.noKeyConfigured:
            return .noKey
        case is SSHConnectionManager.Failure, is OpenSSHEd25519Parser.ParseError, is InvalidOpenSSHKey:
            return .badKey
        case is SocketAddressError:
            return .nameNotFound
        default:
            // Citadel's internal error for "closed before login finished".
            if String(describing: type(of: error)) == "Disconnected" { return .reset }
            let ns = error as NSError
            return ns.domain == NSPOSIXErrorDomain ? kind(errno: Int32(ns.code)) : .other
        }
    }

    static func kind(errno code: Int32) -> Kind {
        switch code {
        case ECONNRESET, EPIPE, ECONNABORTED, ENOTCONN: .reset
        case ECONNREFUSED: .refused
        case ETIMEDOUT: .timeout
        // iOS reports a denied Local Network permission as "no route".
        case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN, EPERM, EACCES, EADDRNOTAVAIL: .noRoute
        default: .other
        }
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? ConnectionProblem { return e.technical }
        if let e = error as? HostKeyRejected {
            return (e.saved.map { "Saved: \($0.fingerprint)\n" } ?? "") + "Now: \(e.offered.fingerprint)"
        }
        if let e = error as? IOError { return "errno \(e.errnoCode): \(e.description)" }
        return String(String(describing: error).prefix(300))
    }
}
