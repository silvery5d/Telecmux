import Citadel
import Foundation
import Network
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
    /// Which of the host's addresses the connection uses.
    private(set) var address: String?
    /// Addresses that answered with a different key while another one worked.
    private(set) var rejected: [HostKeyRejected] = []

    let avatars: AvatarStore
    @ObservationIgnored private var chats: [String: ChatModel] = [:]
    private let ssh: SSHConnectionManager
    /// Counts connections, to tell which one a failure belongs to.
    private var generation = 0
    private var connecting: Task<Void, Error>?
    private var check: Task<Void, Never>?
    private static let timeout: Duration = .seconds(30)
    private static let checkTimeout: Duration = .seconds(6)

    init(host: Host, ssh: SSHConnectionManager? = nil) {
        self.host = host
        self.ssh = ssh ?? SSHConnectionManager()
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
        let (connection, address) = (generation, address ?? host.hostname)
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
            // Someone else may have closed this connection already, and a new
            // one may be up by now.
            let ours = connection == generation
            if ours { disconnect() }
            throw RemoteBackendError(
                message: "Lost the connection to \(host.displayName)",
                code: RemoteBackendError.connectionLost,
                problem: ours
                    ? ConnectionProblem(error, host: address, port: host.port)
                    : ConnectionProblem(kind: .interrupted, host: address, port: host.port, technical: ""))
        }
    }

    func disconnect() {
        generation += 1
        connecting?.cancel()
        connecting = nil
        check?.cancel()
        ssh.disconnect()
        isConnected = false
        address = nil
    }

    /// The phone changed networks. A connection through Tailscale usually
    /// survives that and one over the old Wi-Fi does not, so ask the Mac
    /// instead of guessing. Without this, a dead connection goes unnoticed
    /// until a command times out.
    func networkChanged() {
        guard isConnected else { return }
        check?.cancel()
        check = Task { [ssh] in
            do {
                _ = try await Self.withTimeout(Self.checkTimeout) { try await ssh.exec("true") }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                logger.info("connection did not survive the network change")
                disconnect()
            }
        }
    }

    /// The owner decided that this is the Mac's key now.
    func trust(_ key: HostKey) throws {
        try ssh.trust(key, for: host)
        disconnect()
        rejected = []
    }

    private func ensureConnected() async throws {
        do {
            try await joinConnection()
        } catch is CancellationError {
            // `disconnect` stopped the attempt. Nothing was sent, so try once more.
            try Task.checkCancellation()
            do { try await joinConnection() } catch is CancellationError {
                let problem = ConnectionProblem(kind: .interrupted, host: host.hostname, port: host.port, technical: "")
                throw RemoteBackendError(message: problem.cause, code: RemoteBackendError.unreachable, problem: problem)
            }
        }
    }

    /// Connects, or waits for the attempt already under way.
    private func joinConnection() async throws {
        if isConnected {
            if ssh.isAlive { return }
            disconnect()   // the Mac hung up; nothing was sent yet, so just reconnect
        }
        if let connecting { return try await connecting.value }
        let task = Task {
            do {
                let connected = try await ssh.connect(to: host)
                isConnected = true
                address = connected.address
                rejected = connected.rejected
            } catch let error as CancellationError {
                throw error
            } catch {
                let problem = error as? ConnectionProblem
                    ?? ConnectionProblem(error, host: host.hostname, port: host.port)
                throw RemoteBackendError(message: problem.cause, code: RemoteBackendError.unreachable, problem: problem)
            }
        }
        connecting = task
        defer { if connecting == task { connecting = nil } }
        try await task.value
    }

    /// A dead TCP connection can leave an exec hanging for minutes. Does not
    /// wait for the work to notice: the SSH library does not react to being
    /// cancelled while it opens a channel.
    nonisolated static func withTimeout<T: Sendable>(
        _ limit: Duration, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let (results, sink) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let working = Task {
            do { sink.yield(.success(try await work())) } catch { sink.yield(.failure(error)) }
        }
        let clock = Task {
            try await Task.sleep(for: limit)
            sink.yield(.failure(ChannelError.connectTimeout(.seconds(limit.components.seconds))))
        }
        defer {
            working.cancel()
            clock.cancel()
        }
        // The stream ends without a result only when the caller is cancelled.
        guard let result = await results.first(where: { _ in true }) else { throw CancellationError() }
        return try result.get()
    }
}

/// Hands out one `HostLink` per host for the life of the app.
@MainActor
@Observable
final class HostLinks {
    @ObservationIgnored private var links: [UUID: HostLink] = [:]
    @ObservationIgnored private let network = NWPathMonitor()

    init() {
        network.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.links.values.forEach { $0.networkChanged() } }
        }
        network.start(queue: .main)
    }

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
