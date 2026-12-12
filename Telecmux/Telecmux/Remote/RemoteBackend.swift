import Foundation

/// Runs one shell command on the Mac and returns stdout.
typealias RemoteExec = @Sendable (String) async throws -> String

/// A Mac-side app TeleOrca can drive over SSH exec. Implementations are
/// stateless command builders + parsers around a `RemoteExec`.
protocol RemoteBackend: Sendable {
    var kind: BackendKind { get }

    /// Verify the CLI exists and its app answers. Throws a user-facing error.
    func probe() async throws

    /// Workspaces, the panes of the selected (or default) workspace, and the
    /// attention list.
    func board(selectedWorkspaceID: String?) async throws -> RemoteBoard

    /// Plain text of what the target currently shows. `lines` is a hint for
    /// how much history to include; backends may ignore it.
    func readScreen(_ target: RemoteTarget, lines: Int) async throws -> String

    /// Type text into a terminal and press Enter.
    func submit(_ text: String, to target: RemoteTarget) async throws
}

struct RemoteBackendError: LocalizedError, Equatable {
    let message: String
    var code: String? = nil
    /// Set when the connection itself is the problem.
    var problem: ConnectionProblem? = nil

    /// The command may or may not have run.
    static let connectionLost = "connection_lost"
    /// SSH never connected, so nothing ran.
    static let unreachable = "unreachable"

    var errorDescription: String? { message }

    static func wrap(_ error: Error) -> RemoteBackendError {
        error as? RemoteBackendError ?? RemoteBackendError(message: error.localizedDescription)
    }
}

enum RemoteBackendFactory {
    static func make(_ kind: BackendKind, exec: @escaping RemoteExec) -> any RemoteBackend {
        switch kind {
        case .orca: OrcaBackend(exec: exec)
        case .cmux: CmuxBackend(exec: exec)
        }
    }
}

/// POSIX-safe single-quoting: wrap in `'…'`, replace any `'` with `'\''`.
func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
