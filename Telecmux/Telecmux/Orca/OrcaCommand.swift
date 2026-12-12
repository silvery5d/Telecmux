import Foundation

/// Builds remote shell command strings that invoke the Orca CLI.
///
/// - The CLI is called by absolute path: it works from a clean
///   non-interactive SSH env with no Orca variables and no PATH setup.
/// - Every command takes `--json`; the reply is `{"id","ok","result"}` on
///   stdout, and on failure `{"ok":false,"error":{...}}` on stdout with a
///   non-zero exit. Commands end in `|| true` so the SSH exec still returns
///   that JSON instead of a bare exit-status error.
/// - Text payloads containing control bytes round-trip through base64 so
///   no shell ever sees a raw control character.
enum OrcaCommand {
    static let defaultCLIPath: String = {
        #if DEBUG
        // Lets a simulator build talk to scripts/fake-orca.py instead.
        if let path = ProcessInfo.processInfo.environment["TELEORCA_CLI"] { return path }
        #endif
        return "/Applications/Orca.app/Contents/Resources/bin/orca"
    }()

    /// Separator printed between the replies of a combined board call.
    static let recordSeparator: Character = "\u{1E}"

    static func cli(_ path: String = defaultCLIPath) -> String { shellQuote(path) }

    static func status(cli path: String = defaultCLIPath) -> String {
        "\(cli(path)) status --json || true"
    }

    static func worktreePS(cli path: String = defaultCLIPath) -> String {
        "\(cli(path)) worktree ps --json || true"
    }

    static func terminalList(worktree: String? = nil, cli path: String = defaultCLIPath) -> String {
        var s = "\(cli(path)) terminal list --json"
        if let worktree { s += " --worktree \(shellQuote("id:" + worktree))" }
        return s + " || true"
    }

    static func agentList(cli path: String = defaultCLIPath) -> String {
        "\(cli(path)) agent list --json || true"
    }

    /// One SSH round trip for the whole board: worktrees, terminals and
    /// agents, separated by ASCII RS (0x1E).
    static func board(cli path: String = defaultCLIPath) -> String {
        joined([worktreePS(cli: path), terminalList(cli: path), agentList(cli: path)])
    }

    /// Rendered screen (current frame, not scrollback).
    static func readScreen(handle: String, cli path: String = defaultCLIPath) -> String {
        "\(cli(path)) terminal read --terminal \(shellQuote(handle)) --screen --json || true"
    }

    /// Type text into a terminal and press Enter.
    static func terminalSend(handle: String, text: String, cli path: String = defaultCLIPath) -> String {
        "\(cli(path)) terminal send --terminal \(shellQuote(handle)) --text \(payload(text)) --enter --json || true"
    }

    // MARK: - bots and chats

    /// One round trip for the bot list: bots, their home workspaces, and the
    /// state and last message of every chat.
    static func botList(cli path: String = defaultCLIPath) -> String {
        joined(["\(cli(path)) bot list --json || true", worktreePS(cli: path), agentList(cli: path)])
    }

    static func botChats(bot name: String, cli path: String = defaultCLIPath) -> String {
        "\(cli(path)) bot chats --bot \(shellQuote(name)) --json || true"
    }

    /// `agent read` returns at most this many entries, always the newest.
    static let maxHistory = 100

    static func agentRead(id: String, limit: Int, cli path: String = defaultCLIPath) -> String {
        let n = min(max(limit, 1), maxHistory)
        return "\(cli(path)) agent read \(shellQuote(address(id))) --limit \(n) --json || true"
    }

    /// Send a message to a chat as the owner. Without `steer` it queues
    /// behind a running turn.
    static func agentSend(id: String, text: String, steer: Bool = false,
                          cli path: String = defaultCLIPath) -> String {
        "\(cli(path)) agent send \(shellQuote(address(id))) --text \(payload(text))\(steer ? " --now" : "") --json || true"
    }

    private static func address(_ id: String) -> String { RemoteTarget.chat(id).ref }

    private static func joined(_ commands: [String]) -> String {
        commands.map { "{ \($0); }" }.joined(separator: "; printf '\\036'; ")
    }

    /// Shell word that expands to exactly `text`.
    static func payload(_ text: String) -> String {
        let needsB64 = text.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" || $0.value == 0x7F }
        guard needsB64 else { return shellQuote(text) }
        let b64 = Data(text.utf8).base64EncodedString()
        return "\"$(printf %s \(shellQuote(b64)) | base64 -d)\""
    }
}
