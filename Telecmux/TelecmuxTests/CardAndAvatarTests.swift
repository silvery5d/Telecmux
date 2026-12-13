import Testing
import Foundation
import UIKit
@testable import TeleOrca

/// Cards in the shape Orca 1.4.301 stores them, with invented content.
private enum Sample {
    static let two = #"""
    {"ok":true,"orcaVersion":"1.4.301","result":{"fence":6,"cards":[{"itemId":"orca:prompt-1","revision":1,"body":{"kind":"question","question":"2 grouped questions","options":[],"questions":[
      {"id":"q1","question":"Which bed?","header":"Bed","multiSelect":false,"options":[{"id":"q1:choice-1","label":"North","description":"More sun"},{"id":"q1:choice-2","label":"South"}],"freeTextQuestionId":"q1","skippable":true},
      {"id":"q2","question":"Which herbs?","multiSelect":true,"options":[{"id":"q2:choice-1","label":"Basil"},{"id":"q2:choice-2","label":"Mint"}],"freeTextQuestionId":"q2"}],
      "resolution":{"state":"pending","selectedOptionId":null,"resolvedBy":null,"resolvedAt":null}}}]}}
    """#

    static func approval(_ extra: String, options: String? = nil) -> String {
        let options = options ?? #"[{"id":"allow","label":"Allow","intent":"allow_once"},{"id":"allowForSession","label":"Allow for this session","intent":"allow_always"},{"id":"deny","label":"Deny","intent":"reject_once"}]"#
        return #"{"ok":true,"orcaVersion":"1.4.301","result":{"fence":2,"cards":[{"itemId":"orca:prompt-2","revision":3,"body":{"kind":"approval","title":"Allow Bash?","options":\#(options),\#(extra)}}]}}"#
    }

    static func cards(_ raw: String) throws -> [AgentCard] {
        try OrcaBridge.decode(OrcaCardList.self, from: raw).agentCards()
    }

    static func approvalBody(_ raw: String) throws -> AgentCard.Approval {
        guard case .approval(let a) = try cards(raw)[0].body else { throw CancellationError() }
        return a
    }

    static func questions(_ raw: String) throws -> [AgentCard.Question] {
        guard case .question(let q) = try cards(raw)[0].body else { throw CancellationError() }
        return q
    }
}

@Suite("Question cards")
struct QuestionCardTests {
    @Test func readsEveryQuestion() throws {
        let card = try Sample.cards(Sample.two)[0]
        #expect((card.itemID, card.revision, card.fence) == ("orca:prompt-1", 1, 6))
        let q = try Sample.questions(Sample.two)
        #expect(q.map(\.multiSelect) == [false, true])
        #expect(q.map(\.skippable) == [true, false])
        #expect(q[0].options.map(\.label) == ["North", "South"])
        #expect(q[0].options[0].detail == "More sun")
        #expect(q[0].allowsText)
    }

    @Test func cardWithoutQuestionListIsOneQuestion() throws {
        let raw = #"{"ok":true,"result":{"fence":1,"cards":[{"itemId":"i","revision":1,"body":{"kind":"question","question":"Go?","options":[{"id":"yes","label":"Yes"}]}}]}}"#
        let q = try Sample.questions(raw)
        #expect(q.map(\.id) == ["q1"])
        #expect(!q[0].allowsText)
    }

    @Test func singleChoiceIsOptionOrText() {
        var a = QuestionAnswer()
        a.toggle("x", multiSelect: false); a.toggle("y", multiSelect: false)
        #expect(a.optionIDs == ["y"])
        a.write("mine", multiSelect: false)
        #expect(a.optionIDs.isEmpty)
        a.toggle("x", multiSelect: false)
        #expect(a.text.isEmpty)
        a.toggle("x", multiSelect: false)
        #expect(a.isEmpty)
    }

    @Test func multipleChoiceKeepsBoth() {
        var a = QuestionAnswer()
        a.toggle("x", multiSelect: true); a.toggle("y", multiSelect: true); a.write("z", multiSelect: true)
        #expect(a.optionIDs == ["x", "y"])
        #expect(a.text == "z")
    }

    @Test func sendNeedsEveryQuestionThatCannotBeSkipped() throws {
        let q = try Sample.questions(Sample.two)
        #expect(!q.canSend([:]))
        #expect(!q.canSend(["q1": .init(optionIDs: ["q1:choice-1"])]))
        #expect(!q.canSend(["q2": .init(text: "  \n")]))
        #expect(q.canSend(["q2": .init(text: "thyme")]))
    }

    @Test func answerNamesTheExactCard() throws {
        let card = try Sample.cards(Sample.two)[0]
        let answer = OrcaCardAnswer(.answers(["q2": .init(optionIDs: ["q2:choice-2"], text: " a\nb ")]), to: card, sessionID: "s")
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(answer)) as? [String: Any])
        #expect(json["op"] as? String == "answer")
        #expect(json["itemId"] as? String == "orca:prompt-1")
        #expect(json["revision"] as? Int == 1)
        #expect(json["fence"] as? Int == 6)
        #expect(json["optionId"] == nil)
        let answers = try #require(json["answers"] as? [[String: Any]])
        #expect(answers.map { $0["questionId"] as? String } == ["q1", "q2"])
        #expect((answers[0]["optionIds"] as? [String]) == [])
        #expect(answers[0]["other"] == nil)
        #expect(answers[1]["other"] as? String == "a\nb")
    }

    @Test func ownerTextNeverReachesTheShell() throws {
        let card = try Sample.cards(Sample.two)[0]
        let nasty = "'; $(rm -rf x) `id` \"\n"
        let body = try JSONEncoder().encode(OrcaCardAnswer(.answers(["q2": .init(text: nasty)]), to: card, sessionID: "s"))
        let command = try #require(OrcaBridge.command(request: body, cli: "/Applications/Orca.app/Contents/Resources/bin/orca"))
        #expect(!command.contains("rm -rf"))
        #expect(!command.contains("\n"))
        #expect(command.contains("ELECTRON_RUN_AS_NODE=1 '/Applications/Orca.app/Contents/MacOS/Orca' - '"))
        #expect(command.contains(shellQuote(body.base64EncodedString())))
        // The script is part of the app.
        #expect(OrcaBridge.script != nil)
    }
}

@Suite("Approval cards")
struct ApprovalCardTests {
    @Test func offersOnlyOneTimeChoices() throws {
        let a = try Sample.approvalBody(Sample.approval(#""toolName":"Bash","decisionReason":"Needs network","detail":"curl example.com""#))
        #expect(a.content == "curl example.com")
        #expect(a.allow?.id == "allow")
        #expect(a.deny?.id == "deny")
        #expect(a.notes == ["Bash", "Needs network"])
    }

    @Test func standingPermissionIsNeverTheAllowButton() throws {
        let options = #"[{"id":"always","label":"Allow","intent":"allow_always"},{"id":"plain","label":"Allow"},{"id":"deny","label":"Deny","intent":"reject_once"}]"#
        let a = try Sample.approvalBody(Sample.approval(#""toolName":"Bash","detail":"ls""#, options: options))
        #expect(a.allow == nil)
        #expect(a.deny?.id == "deny")
    }

    @Test(arguments: [
        #""detail":"because I need it""#,                                   // no tool name: may be a reason
        #""toolName":"Bash","detail":null"#,
        #""toolName":"Bash","detail":"  ""#,
        #""toolName":"Bash","detail":"\#(String(repeating: "x", count: 4000))""#,   // cut by Orca
        #""toolName":"Bash","detail":"head\n[Orca: output truncated, 9 bytes total]""#,
        #""subject":{"kind":"url","url":"https://example.com"},"toolName":"Open","detail":"x""#,
        #""subject":{"kind":"hologram"},"toolName":"Open","detail":"x""#,
    ])
    func noAllowWithoutTheFullAction(_ extra: String) throws {
        let a = try Sample.approvalBody(Sample.approval(extra))
        #expect(a.content == nil)
        #expect(a.allow == nil)
        #expect(a.deny != nil)
    }

    @Test func planIsShownWhole() throws {
        let long = String(repeating: "Dig. ", count: 2000)
        let a = try Sample.approvalBody(Sample.approval(#""subject":{"kind":"plan","text":"\#(long)"},"detail":"cut""#))
        #expect(a.content == long)
        #expect(a.allow != nil)
    }
}

@Suite("Answering")
@MainActor
struct CardDeskTests {
    /// Stands in for the Mac. Counts answers, because sending twice would be
    /// the worst bug here.
    actor Mac: Sendable {
        var sent = 0
        var open = true
        var answerReply: Result<String, RemoteBackendError>
        var listReply: String?
        var closesOnAnswer = true

        init(_ reply: Result<String, RemoteBackendError>, closesOnAnswer: Bool = true, list: String? = nil) {
            answerReply = reply
            self.closesOnAnswer = closesOnAnswer
            listReply = list
        }

        func run(_ command: String) throws -> String {
            let encoded = command.split(separator: "'").last { $0.count > 40 } ?? ""
            let request = String(decoding: Data(base64Encoded: String(encoded)) ?? Data(), as: UTF8.self)
            if request.contains(#""op":"answer""#) {
                sent += 1
                if closesOnAnswer { open = false }
                return try answerReply.get()
            }
            return listReply ?? (open ? Sample.two : #"{"ok":true,"result":{"fence":6,"cards":[]}}"#)
        }
    }

    private func desk(_ mac: Mac) -> CardDesk {
        CardDesk(chatID: "orca_session_id:abc", backend: OrcaBackend(exec: { try await mac.run($0) }))
    }

    private let lost = RemoteBackendError(message: "gone", code: RemoteBackendError.connectionLost)

    private func answerFirst(_ desk: CardDesk) async throws {
        await desk.refresh(pending: true)
        guard case .ready(let cards) = desk.status else { Issue.record("no card"); return }
        await desk.reply(.answers(["q2": .init(optionIDs: ["q2:choice-1"])]), to: cards[0])
    }

    @Test func lookingNeverAnswers() async {
        let mac = Mac(.failure(lost))
        let desk = desk(mac)
        for _ in 0..<3 { await desk.refresh(pending: true) }
        #expect(await mac.sent == 0)
    }

    @Test func acceptedAnswerRemovesTheCard() async throws {
        let mac = Mac(.success(#"{"ok":true,"result":{"accepted":true}}"#))
        let desk = desk(mac)
        try await answerFirst(desk)
        #expect(desk.status == .none)
        #expect(desk.notice == nil)
        #expect(await mac.sent == 1)
    }

    @Test(arguments: [
        #"{"accepted":false,"code":"card_changed","reason":null,"message":null}"#,
        #"{"accepted":false,"code":"agent_session_item_revision_stale","reason":"promptMoved","message":"moved"}"#,
        #"{"accepted":false,"code":"agent_session_already_resolved","reason":"promptAlreadyResolved","message":"done"}"#,
        #"{"accepted":false,"code":"agent_session_operation_invalid","reason":"promptGone","message":"gone"}"#,
    ])
    func staleCardSaysSo(_ refusal: String) async throws {
        let mac = Mac(.success(#"{"ok":true,"result":\#(refusal)}"#))
        let desk = desk(mac)
        try await answerFirst(desk)
        #expect(desk.notice?.contains("already answered or has changed") == true)
        #expect(desk.status == .none)
        #expect(await mac.sent == 1)
    }

    @Test func lostReplyReadsTheCardInsteadOfResending() async throws {
        let arrived = Mac(.failure(lost))
        let first = desk(arrived)
        try await answerFirst(first)
        #expect(first.notice?.contains("no longer open") == true)
        #expect(await arrived.sent == 1)

        let missed = Mac(.failure(lost), closesOnAnswer: false)
        let second = desk(missed)
        try await answerFirst(second)
        #expect(second.notice?.contains("still open") == true)
        #expect(await missed.sent == 1)
        guard case .ready = second.status else { Issue.record("card should still be there"); return }
    }

    @Test(arguments: [
        "", "Segmentation fault", #"{"ok":true,"orcaVersion":"9.9.9","result":{"items":[]}}"#,
        #"{"ok":false,"orcaVersion":"9.9.9","error":{"code":"unsupported","message":"This Orca version works differently"}}"#,
        #"{"ok":true,"result":{"fence":1,"cards":[{"itemId":"i","revision":1,"body":{"kind":"riddle"}}]}}"#,
    ])
    func surprisesFallBackToOrca(_ reply: String) async {
        let desk = desk(Mac(.failure(lost), list: reply))
        await desk.refresh(pending: true)
        guard case .unavailable(let reason) = desk.status else { Issue.record("\(desk.status)"); return }
        if reply.contains("9.9.9") { #expect(reason.contains("Orca 9.9.9")) }
    }
}

@Suite("Avatars")
@MainActor
struct AvatarTests {
    private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    private func png(_ color: UIColor) -> String {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData {
            color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }.base64EncodedString()
    }

    private func entries(_ json: String) throws -> [OrcaAvatarList.Entry] {
        try OrcaBridge.decode(OrcaAvatarList.self, from: #"{"ok":true,"result":{"avatars":[\#(json)]}}"#).avatars
    }

    @Test func mascotGetsATileAndAnUploadDoesNot() throws {
        let store = AvatarStore(hostID: UUID(), root: folder())
        store.apply(try entries(##"{"id":"a","key":"a1","mascot":true,"color":"#ff0000","image":"\##(png(.white))"},{"id":"b","key":"b1","mascot":false,"color":null,"image":"\##(png(.white))"},{"id":"c","key":"c1","mascot":true,"color":null,"image":null}"##))
        #expect(store.avatars["a"]?.background == UIColor(red: 1, green: 0, blue: 0, alpha: 1))
        #expect(store.avatars["b"] != nil)
        #expect(store.avatars["b"]?.background == nil)
        #expect(store.avatars["c"] == nil)   // the list shows the initial
    }

    @Test func cacheSurvivesARestartAndFollowsChanges() async throws {
        let root = folder(), host = UUID()
        let store = AvatarStore(hostID: host, root: root)
        store.apply(try entries(#"{"id":"a","key":"a1","mascot":true,"color":null,"image":"\#(png(.white))"}"#))

        let next = AvatarStore(hostID: host, root: root)
        #expect(next.avatars["a"] != nil)
        // It tells the Mac what it has, and keeps the picture when the Mac
        // leaves out the bytes.
        let unchanged = try entries(##"{"id":"a","key":"a1","mascot":true,"color":"#00ff00"}"##)
        await next.refresh { known in
            #expect(known == ["a": "a1"])
            return unchanged
        }
        #expect(next.avatars["a"]?.background == UIColor(red: 0, green: 1, blue: 0, alpha: 1))

        // A new picture replaces the old one, a deleted bot goes.
        next.apply(try entries(#"{"id":"b","key":"b2","mascot":false,"color":null,"image":"\#(png(.red))"}"#))
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("avatars/\(host.uuidString)").path)
        #expect(Set(files) == ["index.json", "b2.img"])
    }

    @Test func failureKeepsThePictures() async throws {
        let store = AvatarStore(hostID: UUID(), root: folder())
        store.apply(try entries(#"{"id":"a","key":"a1","mascot":true,"color":null,"image":"\#(png(.white))"}"#))
        await store.refresh(force: true) { _ in throw CancellationError() }
        #expect(store.avatars["a"] != nil)
    }

    @Test func rubbishIsIgnored() throws {
        let store = AvatarStore(hostID: UUID(), root: folder())
        store.apply(try entries(#"{"id":"a","key":"../../x","mascot":true,"color":"blue","image":"bm90IGFuIGltYWdl"}"#))
        #expect(store.avatars.isEmpty)
        #expect(AvatarStore.color("#12345") == nil)
    }
}
