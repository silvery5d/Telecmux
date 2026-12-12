import Testing
import Foundation
import UIKit
@testable import TeleOrca

@Suite("Bot list")
struct BotListTests {
    private func bots() throws -> [BotSummary] {
        let sep = String(OrcaCommand.recordSeparator)
        return try OrcaBackend.parseBots(
            fixture("orca-bot-list") + sep + fixture("orca-worktree-ps") + sep + fixture("orca-agent-list"))
    }

    @Test func newestActivityFirst() throws {
        #expect(try bots().map(\.name) == ["Recipe Bot", "Garden Planner", "Travel Scout"])
    }

    @Test func stateAndPreviewComeFromTheBotsOwnChats() throws {
        let bots = try bots()
        let garden = try #require(bots.first { $0.name == "Garden Planner" })
        // One chat waits, one is done: the bot needs you. The working agent
        // in the worktree it started is not one of its chats.
        #expect(garden.status == .needsPerson)
        #expect(garden.chatIDs.count == 2)
        #expect(garden.lastMessage == "Done. The tomato bed is planned, see the list.")
        #expect(garden.updatedAt == Date(timeIntervalSince1970: 1_797_000_002))
        #expect(bots.first { $0.name == "Recipe Bot" }?.status == .working)
    }

    @Test func botWithoutAChatIsUnavailable() throws {
        let scout = try #require(try bots().first { $0.name == "Travel Scout" })
        #expect(scout.status == .unavailable)
        #expect(scout.chatIDs.isEmpty)
    }

    @Test func truncatedOutputThrows() {
        #expect(throws: RemoteBackendError.self) { _ = try OrcaBackend.parseBots("{}") }
    }
}

@Suite("Bot chats")
struct BotChatTests {
    @Test func chatIDsAreSessionIDs() async throws {
        let reply = try fixture("orca-bot-chats")
        let chats = try await OrcaBackend(exec: { _ in reply }).chats(ofBot: "Garden Planner")
        #expect(chats.count == 2)
        let agents = try OrcaBackend.decode(OrcaAgentList.self, from: fixture("orca-agent-list")).agents
        #expect(Set(chats.map(\.id)).isSubset(of: agents.map(\.orcaSessionId)))
        // Home wins although the other chat is more recent.
        let preferred = try #require(BotChat.preferred(in: chats))
        #expect(preferred.isHome)
        #expect(preferred.displayTitle == "Home Chat")
    }

    @Test func closedHomeChatIsSkipped() {
        let chats = [BotChat(id: "a", title: "Home", isHome: true, isClosed: true),
                     BotChat(id: "b", title: "Other", isHome: false, isClosed: false)]
        #expect(BotChat.preferred(in: chats)?.id == "b")
        #expect(BotChat.preferred(in: [chats[0]]) == nil)
    }
}

@Suite("Chat transcript")
struct TranscriptTests {
    private func read(_ name: String) throws -> ChatTranscript {
        OrcaBackend.transcript(try OrcaBackend.decode(OrcaAgentRead.self, from: fixture(name)))
    }

    @Test func messagesToolsAndErrors() throws {
        let t = try read("orca-agent-read")
        #expect(t.entries[1] == .assistant("ready"))
        #expect(t.entries.contains(.question("Tea or coffee?", pending: false)))
        #expect(t.entries.contains { if case .error = $0 { true } else { false } })
        #expect(!t.isWorking)
        #expect(!t.pendingQuestion)
    }

    @Test func pendingQuestionStopsTheTurn() throws {
        let t = try read("orca-agent-read-question")
        #expect(t.entries.last == .question("Tea or coffee?", pending: true))
        #expect(t.pendingQuestion)
        // The question's own tool call is still "running".
        #expect(!t.isWorking)
    }

    @Test func agentMailIsNotTheOwnerSpeaking() throws {
        let mail = """
        ──── From: ORCA:ITEMS (orca:items) (status) ────
        Subject: Item 3 moved
        The compost arrived.
        [Payload: {"n":3}]
        ────────────────────
        ──── From: DISPATCH:X (dispatch:x) [HIGH] (question) ────
        Subject: Which bed?
        North or south?
        [Agent mail. Answer only what it asks.]
        """
        let read = OrcaAgentRead(orcaSessionId: nil, kind: "chat", state: "done", limited: false, entries: [
            .init(kind: "message", role: "user", text: mail, name: nil, state: nil, pending: nil),
            .init(kind: "message", role: "assistant", text: "NO_REPLY", name: nil, state: nil, pending: nil),
            .init(kind: "message", role: "user", text: "From: me", name: nil, state: nil, pending: nil),
        ])
        let entries = OrcaBackend.transcript(read).entries
        #expect(entries.count == 2)
        guard case .mail(let m) = entries[0] else { Issue.record("expected mail"); return }
        #expect(m.subject == "Item 3 moved; Which bed?")
        #expect(m.body == "The compost arrived.\nNorth or south?")
        #expect(entries[1] == .user("From: me"))
    }

    @Test func unknownKindsDegrade() throws {
        let json = #"{"ok":true,"result":{"entries":[{"kind":"approval","text":"Run rm?","pending":true},{"kind":"memo","text":"hi"},{"kind":"blank"}],"state":"working"}}"#
        let t = OrcaBackend.transcript(try OrcaBackend.decode(OrcaAgentRead.self, from: json))
        #expect(t.entries == [.question("Run rm?", pending: true), .note("hi")])
    }
}

@Suite("Sending to a chat")
struct ChatSendTests {
    @Test func deliveryFromReceipt() async throws {
        let sent = try fixture("orca-agent-send"), queued = try fixture("orca-agent-send-queued")
        #expect(try await OrcaBackend(exec: { _ in sent }).sendMessage("x", chatID: "a", steer: false) == .submitted)
        #expect(try await OrcaBackend(exec: { _ in queued }).sendMessage("x", chatID: "a", steer: false) == .queued)
    }

    @Test @MainActor func refusedMessageIsMarkedNotSent() async {
        let refusal = #"{"ok":false,"error":{"code":"agent_unknown","message":"No agent"}}"#
        let model = ChatModel(chatID: "a", backend: OrcaBackend(exec: { _ in refusal }))
        await model.send("hello")
        #expect(model.timeline.pending.map(\.state) == [.failed("Orca no longer has this chat")])
        model.reclaim(model.timeline.pending[0])
        #expect(model.draft == "hello")
        #expect(model.timeline.pending.isEmpty)
    }

    @Test @MainActor func lostReplyIsUnknownAndNotRepeated() async {
        actor Count { var sends = 0; func hit() { sends += 1 } }
        let count = Count()
        let model = ChatModel(chatID: "a", backend: OrcaBackend(exec: { cmd in
            if cmd.contains("agent send") { await count.hit() }
            throw RemoteBackendError(message: "gone", code: RemoteBackendError.connectionLost)
        }))
        await model.send("hello")
        #expect(model.timeline.pending.map(\.state) == [.unknown])
        #expect(await count.sends == 1)
    }

    @Test @MainActor func queuedMessageStaysUntilHistoryHasIt() async throws {
        let history = try fixture("orca-agent-read-question"), queued = try fixture("orca-agent-send-queued")
        let later = try fixture("orca-agent-read")
        actor Phase { var answered = false; func answer() { answered = true } }
        let phase = Phase()
        let model = ChatModel(chatID: "a", backend: OrcaBackend(exec: { cmd in
            cmd.contains("agent send") ? queued : await phase.answered ? later : history
        }))
        await model.refresh()
        await model.send("Coffee")
        #expect(model.timeline.pending.map(\.state) == [.queued])
        #expect(model.pendingQuestion)
        await phase.answer()
        await model.refresh()
        #expect(model.timeline.pending.isEmpty)
    }
}

@Suite("Chat timeline")
struct ChatTimelineTests {
    @Test func consecutiveToolsFold() {
        let items = ChatTimeline.group([.user("go"), .tool(name: "Read", state: "completed"),
                                        .tool(name: "Bash", state: "failed"), .assistant("done")])
        #expect(items.count == 3)
        #expect(items[1].content == .tools([.init(name: "Read", state: "completed"), .init(name: "Bash", state: "failed")]))
    }

    @Test func rowsKeepTheirIdentityWhenTheWindowSlides() {
        var t = ChatTimeline()
        t.update([.user("a"), .assistant("b"), .user("c"), .assistant("par")])
        let id = t.items[2].id
        // Two old entries fell off, the reply grew, one was added.
        t.update([.user("c"), .assistant("partial"), .user("d")])
        #expect(t.items[0].id == id)
        #expect(t.endIndex == 5)
    }

    @Test func loadingEarlierKeepsIdentity() {
        var t = ChatTimeline()
        t.update([.user("c"), .assistant("d")])
        let id = t.items[0].id
        t.update([.user("a"), .assistant("b"), .user("c"), .assistant("d")])
        #expect(t.items[2].id == id)
    }

    @Test func oldIdenticalMessageDoesNotRetireANewOne() {
        var t = ChatTimeline()
        t.update([.user("ok"), .assistant("fine")])
        _ = t.addPending("ok")
        t.update([.user("ok"), .assistant("fine")])
        #expect(t.pending.count == 1)
        t.update([.user("ok"), .assistant("fine"), .user("ok")])
        #expect(t.pending.isEmpty)
    }

    @Test func sameTextTwiceNeedsTwoArrivals() {
        var t = ChatTimeline()
        _ = t.addPending("ok"); _ = t.addPending("ok")
        t.update([.user("ok")])
        t.update([.user("ok")])   // an unchanged poll must not retire the other
        #expect(t.pending.count == 1)
        t.update([.user("ok"), .user("ok")])
        #expect(t.pending.isEmpty)
    }
}

@Suite("Markdown blocks")
struct MarkdownTests {
    @Test func blocks() {
        let text = """
        ## Plan
        First **line**
        second line

        - one
          more
          - nested
        2. two
        > quoted
        > again

        ```swift
        let a = 1

        # not a heading
        ```
        ---
        """
        #expect(MarkdownBlock.parse(text) == [
            .heading(level: 2, "Plan"),
            .paragraph("First **line**\nsecond line"),
            .listItem(marker: "•", indent: 0, "one\nmore"),
            .listItem(marker: "•", indent: 1, "nested"),
            .listItem(marker: "2.", indent: 0, "two"),
            .quote("quoted\nagain"),
            .code(language: "swift", "let a = 1\n\n# not a heading"),
            .rule,
        ])
    }

    @Test func tables() {
        let text = "| Bed | Plant |\n|---|:--|\n| A | a \\| b |\n| B |\nafter"
        #expect(MarkdownBlock.parse(text) == [
            .table(header: ["Bed", "Plant"], rows: [["A", "a | b"], ["B", ""]]),
            .paragraph("after"),
        ])
    }

    @Test func streamingFenceRunsToTheEnd() {
        #expect(MarkdownBlock.parse("```\nabc") == [.code(language: nil, "abc")])
    }

    @Test func pipeWithoutRuleIsText() {
        #expect(MarkdownBlock.parse("a | b") == [.paragraph("a | b")])
    }

    @Test func onlyWebLinksStayTappable() {
        let a = MarkdownBlock.inline("[x](item:25) [y](https://example.com)")
        #expect(a.runs.compactMap { $0.link?.absoluteString } == ["https://example.com"])
        #expect(String(a.characters) == "x y")
    }
}

@Suite("Icons")
struct IconTests {
    @Test func bundledFontDrawsIconsAndPowerline() throws {
        let font = try #require(UIFont(name: Icons.fontName, size: 12))
        for glyph in [Icons.send, Icons.microphone, Icons.folder, Icons.question, "\u{e0b0}", "\u{e0a0}"] {
            var chars = Array(glyph.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: chars.count)
            #expect(CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count))
        }
    }
}
