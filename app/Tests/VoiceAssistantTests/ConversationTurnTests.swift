import XCTest
@testable import VoiceAssistantLibrary

/// Whole turns: the words go in, a fake Brain replies, the tools act on a
/// pretend Mac.
@MainActor
final class ConversationTurnTests: XCTestCase {
    private var mac: FakeMac!
    private var clipboard: FakeClipboard!
    private var speaker: SilentSpeaker!
    private var engine: ConversationEngine!
    private var emoji: [String] = []
    private var failures: [String] = []
    private var answers: [String] = []

    private func start(_ replies: String...) {
        mac = FakeMac()
        mac.here = .init(app: "Notes", box: 0)
        mac.screens = ["Notes": [TextBox(label: "Note", text: "", isLong: true)]]
        clipboard = FakeClipboard()
        speaker = SilentSpeaker()
        emoji = []; failures = []; answers = []
        let stack = FakeBrain.stack(replies)
        engine = ConversationEngine(
            tools: ToolRunner(clipboard: clipboard, keyboard: FakeKeyboard(mac), places: mac),
            configProvider: { ConversationConfig(mode: .toggle, detectEndOfTurn: true, mainPrompt: "Rules", timings: .automatic) },
            stackProvider: { stack }
        )
        engine.scriptedSpeakingTime = 0
        engine.speakerProvider = { [speaker] _ in speaker! }
        engine.timers = TimerStore(file: nil)
        engine.onEmoji = { [weak self] emoji, motion in if motion == .reaction { self?.emoji.append(emoji) } }
        engine.onToolFailed = { [weak self] in self?.failures.append($0) }
        engine.onAnswer = { [weak self] in self?.answers.append($0) }
    }

    /// The last message of a request.
    private func asked(_ index: Int) -> String { FakeBrain.requests[index].last?["content"] ?? "" }

    func testAnswer() async throws {
        start(#"{"kind":"answer","say":"Lima"}"#)
        try await engine.runScripted("Capital of Peru?", live: true)
        XCTAssertEqual(speaker.said, ["Lima"])
        XCTAssertEqual(answers, ["Lima"])
        XCTAssertTrue(asked(0).hasPrefix("(Now: Notes."), asked(0))
        XCTAssertTrue(asked(0).hasSuffix(")\nCapital of Peru?"), asked(0))
    }

    func testToolsRunInOrderThenTheEmojiShows() async throws {
        start(#"{"kind":"steps","steps":["type","copy"],"do":[{"t":"put","w":"Buy milk.","to":"cursor"},{"t":"put","w":"Eggs","to":"clipboard"}],"say":"✍️"}"#)
        try await engine.runScripted("Type buy milk and copy eggs", live: true)
        XCTAssertEqual(mac.typed, ["Buy milk."])
        XCTAssertEqual(clipboard.text, "Eggs")
        XCTAssertEqual(emoji, ["✍️"])
        XCTAssertEqual(speaker.said, [])
        XCTAssertEqual(answers, ["✍️ (typed 2 words, copied 1 word)"])
    }

    func testALookupGoesBackToTheBrain() async throws {
        start(#"{"kind":"look","do":[{"t":"read","from":"clipboard"}],"say":""}"#, #"{"kind":"answer","say":"Friday"}"#)
        clipboard.text = "Lunch is on Friday."
        try await engine.runScripted("What day is lunch in what I copied?", live: true)
        XCTAssertEqual(asked(1), "(Code: clipboard: \"Lunch is on Friday.\")")
        XCTAssertEqual(FakeBrain.requests[1].count, 4, "System, words, look, what code found")
        XCTAssertEqual(speaker.said, ["Friday"])
    }

    func testAMissingBoxGoesBackToTheBrain() async throws {
        start(#"{"kind":"act","do":[{"t":"put","w":"Hi","to":{"box":"subject"}},{"t":"send"}],"say":"✍️"}"#, #"{"kind":"answer","say":"There's no subject box here."}"#)
        try await engine.runScripted("Put hi in the subject and send it", live: true)
        XCTAssertEqual(asked(1), "(Code: no box called subject. Boxes here: Note.)")
        XCTAssertEqual(FakeBrain.requests[1][2]["content"], #"{"kind":"act","do":[{"t":"put","w":"Hi","to":{"box":"subject"}},{"t":"send"}],"say":""}"#)
        XCTAssertEqual(mac.typed, [""], "Nothing typed, nothing sent")
        XCTAssertEqual(emoji, [])
        XCTAssertEqual(speaker.said, ["There's no subject box here."])
    }

    func testAFailureIsSaidAndShown() async throws {
        start(#"{"kind":"act","do":[{"t":"put","from":"clipboard","to":"cursor"}],"say":"✍️"}"#)
        try await engine.runScripted("Paste it", live: true)
        XCTAssertEqual(failures, ["The clipboard is empty."])
        XCTAssertEqual(speaker.said, ["The clipboard is empty."])
        XCTAssertEqual(emoji, [])
    }

    func testAnUnreadableReplyIsAskedOnceMore() async throws {
        start(#"{"kind":"act","do":[{"t":"find","q":"Tokyo"}],"say":"👍"}"#, #"{"kind":"answer","say":"Sorry, I can't."}"#)
        try await engine.runScripted("Find Tokyo", live: true)
        XCTAssertEqual(FakeBrain.requests.count, 2)
        XCTAssertEqual(speaker.said, ["Sorry, I can't."])
    }

    func testTheNextTurnKeepsTheMessagesAndWhatBelugaSaid() async throws {
        start(#"{"kind":"answer","say":"Lima"}"#, #"{"kind":"act","do":[{"t":"put","w":"Lima","to":"clipboard"}],"say":"📋"}"#)
        try await engine.runScripted("Capital of Peru?", live: true)
        try await engine.runScripted("Copy that", live: true)
        let messages = FakeBrain.requests[1]
        XCTAssertEqual(messages.count, 4)
        XCTAssertEqual(messages[1], FakeBrain.requests[0][1], "Word for word, so it is still cached")
        XCTAssertEqual(messages[2]["content"], #"{"kind":"answer","say":"Lima"}"#)
        XCTAssertTrue(asked(1).contains(#" You just said "Lima".)"#), asked(1))
        XCTAssertEqual(clipboard.text, "Lima")
    }

    func testAClockTimeComesWithItsHint() async throws {
        start(#"{"kind":"act","do":[{"t":"timer","at":"18:00","l":"call Mum"}],"say":"⏰"}"#)
        try await engine.runScripted("Remind me to call Mum at six pm", live: true)
        XCTAssertTrue(asked(0).hasSuffix("at six pm\n(Code: that time is 18:00.)"), asked(0))
        XCTAssertEqual(engine.timers?.items.map(\.label), ["Call Mum"])
    }
}
