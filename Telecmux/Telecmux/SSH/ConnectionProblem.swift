import Citadel
import Foundation
import NIOCore
import NIOPosix

/// A failed connection in words the owner can act on: what happened, what to
/// try, and the original error for small print.
struct ConnectionProblem: LocalizedError, Equatable {
    enum Kind: Equatable {
        case reset, refused, timeout, noRoute, nameNotFound, wrongKey, noKey, badKey, other
    }

    let kind: Kind
    let cause: String
    let nextStep: String
    let technical: String

    var errorDescription: String? { cause }

    init(_ error: Error, host: String, port: Int) {
        self.init(kind: Self.kind(of: error), host: host, port: port, technical: Self.describe(error))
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
            nextStep = "Check that the Mac is awake and that the phone is on the same Wi-Fi, or on the same VPN when you are away."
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
        case .other:
            cause = "Could not connect to \(host)"
            nextStep = "Check that Remote Login is on and the Mac is reachable, then try again."
        }
    }

    static func kind(of error: Error) -> Kind {
        switch error {
        case let e as ConnectionProblem:
            return e.kind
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
        if let e = error as? IOError { return "errno \(e.errnoCode): \(e.description)" }
        return String(String(describing: error).prefix(300))
    }
}
