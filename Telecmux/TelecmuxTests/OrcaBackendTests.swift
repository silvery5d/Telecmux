import Testing
import Foundation
@testable import TeleOrca

/// Fixtures in `Fixtures/` have the exact structure of Orca 1.4.301 `--json`
/// replies, with every name, path, id and message invented. Never commit a
/// raw capture: the repository is public.
func fixture(_ name: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/\(name).json")
    return try String(contentsOf: url, encoding: .utf8)
}

@Suite("Orca JSON parsing")
struct OrcaParsingTests {
    @Test func worktreePS() throws {
        let list = try OrcaBackend.decode(OrcaWorktreeList.self, from: fixture("orca-worktree-ps"))
        #expect(list.worktrees.count == 4)
        let home = try #require(list.worktrees.first)
        #expect(home.workspaceKind == "folder-workspace")
        #expect(home.bot == "Garden Planner")
        #expect(home.botHome == true)
        // Work a bot started carries its name but is not its home.
        let job = list.worktrees[2]
        #expect(job.bot == "Garden Planner")
        #expect(job.botHome != true)
        #expect(job.shortBranch == "feature/watering")
        #expect(job.label == "garden-app")
    }

    @Test func terminalList() throws {
        let list = try OrcaBackend.decode(OrcaTerminalList.self, from: fixture("orca-terminal-list"))
        #expect(list.terminals.count == 2)
        // paneTitle (custom tab title) wins over the cwd-derived title.
        #expect(list.terminals[0].label == "dev server")
        #expect(list.terminals[1].label == "..projects/garden-app")
        #expect(list.terminals[0].previewTail == "$")
    }

    @Test func terminalReadScreen() throws {
        let read = try OrcaBackend.decode(OrcaTerminalRead.self, from: fixture("orca-terminal-read-screen"))
        #expect(read.terminal.source == "screen")
        let rows = OrcaBackend.screenText(read).components(separatedBy: "\n")
        #expect(rows.count == 6)
        #expect(rows[1] == "hello")
        #expect(!rows.contains { $0.hasSuffix(" ") })
    }

    @Test func terminalSendReceipt() throws {
        let res = try OrcaBackend.decode(OrcaTerminalSend.self, from: fixture("orca-terminal-send"))
        #expect(res.send?.accepted == true)
    }

    @Test func errorEnvelopeBecomesFriendlyError() throws {
        let raw = try fixture("orca-error-stale-handle")
        #expect(throws: RemoteBackendError.self) {
            _ = try OrcaBackend.decode(OrcaTerminalRead.self, from: raw)
        }
        do {
            _ = try OrcaBackend.decode(OrcaTerminalRead.self, from: raw)
        } catch let e as RemoteBackendError {
            #expect(e.code == "terminal_handle_stale")
            #expect(e.message.contains("terminal is gone"))
        }
    }

    @Test func emptyOutputExplainsMissingCLI() {
        do {
            _ = try OrcaBackend.decode(OrcaTerminalList.self, from: "  \n")
            Issue.record("expected throw")
        } catch let e as RemoteBackendError {
            #expect(e.code == "no_output")
        } catch {
            Issue.record("wrong error \(error)")
        }
    }
}

@Suite("Orca board assembly")
struct OrcaBoardTests {
    private func combined() throws -> String {
        let sep = String(OrcaCommand.recordSeparator)
        return try fixture("orca-worktree-ps") + sep + fixture("orca-terminal-list") + sep + fixture("orca-agent-list")
    }

    @Test func boardLeavesOutBotHomes() throws {
        let board = try OrcaBackend.parseBoard(combined(), selectedWorkspaceID: nil)
        #expect(board.workspaces.map(\.title).sorted() == ["garden-app", "main"])
        // The only waiting agent in the fixture is a bot's chat.
        #expect(board.attention.isEmpty)
    }

    @Test func defaultSelectionShowsTerminalsAndChats() throws {
        let board = try OrcaBackend.parseBoard(combined(), selectedWorkspaceID: nil)
        let ws = try #require(board.workspaces.first { $0.id == board.selectedWorkspaceID })
        #expect(ws.title == "garden-app")
        #expect(ws.isWorking)
        #expect(board.panes.filter { !$0.isChat }.count == 2)
        let chat = try #require(board.panes.first(where: { $0.isChat }))
        #expect(chat.target.ref.hasPrefix("orca_session_id:"))
        #expect(chat.subtitle == "Done. The tomato bed is planned, see the list.")
    }

    @Test func staleSelectionFallsBack() throws {
        let board = try OrcaBackend.parseBoard(combined(), selectedWorkspaceID: "gone")
        #expect(board.selectedWorkspaceID != "gone")
    }

    @Test func waitingAgentsBecomeAttention() throws {
        let json = #"{"ok":true,"result":{"agents":[{"orcaSessionId":"abc","kind":"chat","state":"blocked","worktreeId":"w1","lastAssistantMessage":"Pick 1 or 2"},{"orcaSessionId":"def","kind":"chat","state":"done","worktreeId":"w1"}]}}"#
        let agents = try OrcaBackend.decode(OrcaAgentList.self, from: json).agents
        let board = OrcaBackend.buildBoard(worktrees: [], terminals: [], agents: agents, selectedWorkspaceID: nil)
        #expect(board.attention.map(\.target) == [.chat("abc")])
        #expect(board.attention.first?.body == "Pick 1 or 2")
    }

    @Test func badBoardOutputThrows() {
        #expect(throws: RemoteBackendError.self) {
            _ = try OrcaBackend.parseBoard("{}", selectedWorkspaceID: nil)
        }
    }
}

@Suite("Orca command building")
struct OrcaCommandTests {
    @Test func usesAbsoluteCLIPath() {
        #expect(OrcaCommand.worktreePS().hasPrefix("'/Applications/Orca.app/Contents/Resources/bin/orca' worktree ps --json"))
        #expect(OrcaCommand.worktreePS().hasSuffix("|| true"))
    }

    @Test func boardJoinsThreeCallsWithRS() {
        let cmd = OrcaCommand.board()
        #expect(cmd.contains("worktree ps --json"))
        #expect(cmd.contains("terminal list --json"))
        #expect(cmd.contains("agent list --json"))
        #expect(cmd.components(separatedBy: "printf '\\036'").count == 3)
    }

    @Test func plainTextIsSingleQuoted() {
        let cmd = OrcaCommand.terminalSend(handle: "term_1", text: "it's done")
        #expect(cmd.contains("--text 'it'\\''s done' --enter"))
    }

    @Test func controlBytesGoThroughBase64() {
        let cmd = OrcaCommand.terminalSend(handle: "term_1", text: "\u{1B}")
        #expect(cmd.contains("$(printf %s 'Gw==' | base64 -d)"))
    }

    @Test func agentSendSpeaksAsOwner() {
        let cmd = OrcaCommand.agentSend(id: "abc", text: "hi\nthere")
        #expect(cmd.contains(" agent send 'orca_session_id:abc' --text 'hi\nthere' --json"))
        #expect(!cmd.contains("orchestration"))
        #expect(!cmd.contains("--now"))
        #expect(OrcaCommand.agentSend(id: "abc", text: "x", steer: true).contains("--now"))
    }

    @Test func botNamesAreQuoted() {
        #expect(OrcaCommand.botChats(bot: "Dev's $(bot)").contains("--bot 'Dev'\\''s $(bot)'"))
    }

    @Test func agentReadClampsLimit() {
        #expect(OrcaCommand.agentRead(id: "x", limit: 500).contains("--limit 100"))
    }

    @Test func targetInference() {
        #expect(RemoteTarget.inferred(from: "orca_session_id:abc").kind == .chat)
        #expect(RemoteTarget.inferred(from: "term_abc").kind == .terminal)
        #expect(RemoteTarget.chat("abc").ref == "orca_session_id:abc")
    }
}
