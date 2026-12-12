import Foundation
import os

private let logger = Logger(subsystem: "com.telecmux.teleorca", category: "Remote")

/// Drives a remote app (Orca or cmux) via short-lived CLI calls over an
/// shared `HostLink`. One controller per screen.
/// All backend-specific command building and parsing lives in the
/// `RemoteBackend`; this class owns state and polling.
@MainActor
@Observable
final class RemoteController {
    enum State: Equatable {
        case unknown
        case ready
        case unreachable(String)
    }

    private(set) var state: State = .unknown
    private(set) var workspaces: [RemoteWorkspace] = []
    private(set) var panes: [RemotePane] = []
    private(set) var attention: [RemoteAttention] = []
    /// The workspace TeleOrca is showing. Switching it on the phone never
    /// changes the Mac's own focus.
    var selectedWorkspaceID: String?
    private(set) var screen: String = ""
    private(set) var lastScreenUpdate: Date?
    private(set) var lastError: String?
    private(set) var sendError: String?

    let backend: any RemoteBackend
    private var pollTask: Task<Void, Never>?

    var backendKind: BackendKind { backend.kind }

    init(link: HostLink) {
        backend = RemoteBackendFactory.make(link.host.backend, exec: link.exec)
    }

    // MARK: - readiness

    func probe() async {
        do {
            try await backend.probe()
            state = .ready
        } catch {
            let ssh = (error as? RemoteBackendError)?.code == RemoteBackendError.unreachable
            state = .unreachable((ssh ? "SSH: " : "") + error.localizedDescription)
        }
    }

    // MARK: - board

    func refreshBoard() async {
        do {
            let board = try await backend.board(selectedWorkspaceID: selectedWorkspaceID)
            workspaces = board.workspaces
            selectedWorkspaceID = board.selectedWorkspaceID
            panes = board.panes
            attention = board.attention
            lastError = nil
        } catch is CancellationError {
        } catch {
            logger.error("board failed: \(error.localizedDescription)")
            lastError = error.localizedDescription
        }
    }

    func selectWorkspace(_ id: String) async {
        selectedWorkspaceID = id
        panes = []
        await refreshBoard()
    }

    // MARK: - per-target

    /// History rows requested per poll (cmux honours it; Orca's screen read
    /// is the current frame). The view deepens this near the loaded top.
    var scrollbackDepth: Int = 300

    func refreshScreen(_ target: RemoteTarget) async {
        do {
            screen = try await backend.readScreen(target, lines: scrollbackDepth)
            lastScreenUpdate = Date()
            lastError = nil
        } catch is CancellationError {
        } catch {
            logger.error("readScreen failed: \(error.localizedDescription)")
            lastError = error.localizedDescription
        }
    }

    /// Type text and press Enter. Returns false when it failed.
    func submit(_ text: String, to target: RemoteTarget) async -> Bool {
        do {
            try await backend.submit(text, to: target)
            sendError = nil
            return true
        } catch {
            sendError = error.localizedDescription
            return false
        }
    }

    // MARK: - polling

    func startScreenPolling(_ target: RemoteTarget, interval: TimeInterval) {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshScreen(target)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func startBoardPolling(interval: TimeInterval) {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshBoard()
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }
}
