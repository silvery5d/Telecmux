import Citadel
import Foundation
import NIOCore
import Observation
import os

private let logger = Logger(subsystem: "com.telecmux.teleorca", category: "HostLink")

/// One SSH connection to a host, shared by every screen showing that host.
///
/// Connects on first use and again after the connection is lost, so a poll
/// loop simply recovers after the phone slept or changed networks. A command
/// is never repeated here: a lost reply does not prove the command did not
/// run, and repeating a send would post a message twice.
@MainActor
@Observable
final class HostLink {
    let host: Host
    private(set) var isConnected = false

    let avatars: AvatarStore
    @ObservationIgnored private var chats: [String: ChatModel] = [:]
    private let ssh = SSHConnectionManager()
    private var connecting: Task<Void, Error>?
    private static let timeout: Duration = .seconds(30)

    init(host: Host) {
        self.host = host
        avatars = AvatarStore(hostID: host.id)
    }

    nonisolated var exec: RemoteExec {
        { [self] command in try await run(command) }
    }

    var orca: OrcaBackend { OrcaBackend(exec: exec) }

    func chat(_ id: String) -> ChatModel {
        if let model = chats[id] { return model }
        let model = ChatModel(chatID: id, backend: orca)
        chats[id] = model
        return model
    }

    func run(_ command: String) async throws -> String {
        try await ensureConnected()
        do {
            return try await Self.withTimeout(Self.timeout) { [ssh] in
                try await ssh.exec(command)
            }
        } catch is CancellationError {
            throw CancellationError()   // view went away; the link is fine
        } catch let e as SSHClient.CommandFailed {
            throw RemoteBackendError(message: "Command failed on the Mac (exit \(e.exitCode))", code: "exit")
        } catch {
            logger.error("exec failed: \(String(describing: error))")
            disconnect()
            throw RemoteBackendError(
                message: "Lost the connection to \(host.displayName)",
                code: RemoteBackendError.connectionLost,
                problem: ConnectionProblem(error, host: host.hostname, port: host.port))
        }
    }

    func disconnect() {
        ssh.disconnect()
        isConnected = false
    }

    private func ensureConnected() async throws {
        if isConnected { return }
        if let connecting { return try await connecting.value }
        let task = Task { [ssh, host] in
            do {
                try await ssh.connect(to: host)
            } catch {
                let problem = ConnectionProblem(error, host: host.hostname, port: host.port)
                throw RemoteBackendError(message: problem.cause, code: RemoteBackendError.unreachable, problem: problem)
            }
        }
        connecting = task
        defer { connecting = nil }
        try await task.value
        isConnected = true
    }

    /// A dead TCP connection can leave an exec hanging for minutes.
    nonisolated static func withTimeout<T: Sendable>(
        _ limit: Duration, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw ChannelError.connectTimeout(.seconds(limit.components.seconds))
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

/// Hands out one `HostLink` per host for the life of the app.
@MainActor
@Observable
final class HostLinks {
    @ObservationIgnored private var links: [UUID: HostLink] = [:]

    func link(for host: Host) -> HostLink {
        if let link = links[host.id], link.host == host { return link }
        links[host.id]?.disconnect()      // host was edited
        let link = HostLink(host: host)
        links[host.id] = link
        return link
    }

    /// iOS drops sockets of a suspended app without telling it. Close them
    /// ourselves; the next poll reconnects.
    func disconnectAll() { links.values.forEach { $0.disconnect() } }
}
