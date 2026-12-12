import Testing
import Foundation
import Citadel
import Network
import NIOCore
@testable import TeleOrca

@Suite("Connection errors")
struct ConnectionProblemTests {
    private func problem(_ error: Error, host: String = "studio.local") -> ConnectionProblem {
        ConnectionProblem(error, host: host, port: 22)
    }

    @Test(arguments: [
        (ECONNRESET, ConnectionProblem.Kind.reset), (EPIPE, .reset), (ECONNREFUSED, .refused),
        (ETIMEDOUT, .timeout), (EHOSTUNREACH, .noRoute), (ENETUNREACH, .noRoute), (EINVAL, .other),
    ])
    func errnoBecomesACause(_ code: Int32, _ kind: ConnectionProblem.Kind) {
        #expect(problem(IOError(errnoCode: code, reason: "connect")).kind == kind)
        #expect(problem(NSError(domain: NSPOSIXErrorDomain, code: Int(code))).kind == kind)
    }

    /// The report that started this: the phone showed only
    /// "NIOCore.IOError error 1" for errno 54.
    @Test func resetIsReadable() {
        let p = problem(IOError(errnoCode: ECONNRESET, reason: "read(descriptor:pointer:size:)"))
        #expect(p.cause == "The connection to studio.local was cut off")
        #expect(p.nextStep.contains("VPN or proxy"))
        #expect(p.technical.contains("errno 54"))
        #expect(!p.cause.contains("NIO"))
    }

    @Test func otherFailures() {
        #expect(problem(ChannelError.connectTimeout(.seconds(30))).kind == .timeout)
        #expect(problem(ChannelError.eof).kind == .reset)
        #expect(problem(SSHClientError.allAuthenticationOptionsFailed).kind == .wrongKey)
        #expect(problem(SSHConnectionManager.Failure.noKeyConfigured).kind == .noKey)
        #expect(problem(SSHConnectionManager.Failure.unsupportedKeyFormat).kind == .badKey)
    }

    @Test func noRouteNamesThePermission() {
        #expect(problem(IOError(errnoCode: EHOSTUNREACH, reason: "connect")).nextStep.contains("Local Network"))
    }

    /// Real sockets, so the mapping is tested against what the SSH library
    /// throws and not only against errors made up here.
    @Test func realSocketErrors() async throws {
        let cutter = try NWListener(using: .tcp, on: .any)
        cutter.newConnectionHandler = { $0.start(queue: .global()); $0.cancel() }
        let port = await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
            cutter.stateUpdateHandler = { if case .ready = $0 { c.resume(returning: Int(cutter.port!.rawValue)) } }
            cutter.start(queue: .global())
        }
        defer { cutter.cancel() }
        // A .local name, because a proxy on the test machine may answer any
        // other unknown name with an address of its own.
        for (host, port, kind) in [("127.0.0.1", 1, ConnectionProblem.Kind.refused),
                                   ("127.0.0.1", port, .reset),
                                   ("no-such-mac-here.local", 22, .nameNotFound)] {
            do {
                _ = try await SSHClient.connect(host: host, port: port,
                                                authenticationMethod: .passwordBased(username: "x", password: "x"),
                                                hostKeyValidator: .acceptAnything(), reconnect: .never)
                Issue.record("connected to \(host)")
            } catch {
                #expect(ConnectionProblem(error, host: host, port: port).kind == kind, "\(error)")
            }
        }
    }
}
