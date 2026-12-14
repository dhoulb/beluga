import XCTest
@testable import VoiceAssistantLibrary

// MARK: - Fakes

/// A clipboard in memory. Never touches the real one.
final class FakeClipboard: Clipboard {
    var text: String?
    var concealed = false
    private(set) var changeCount = 0

    func readText() -> ClipboardRead {
        if concealed { return .concealed }
        guard let text, !text.isEmpty else { return .empty }
        return text.count > SystemClipboard.maxRead ? .tooLarge : .text(text)
    }

    @discardableResult
    func write(_ text: String, transient: Bool) -> Int {
        self.text = text
        changeCount += 1
        return changeCount
    }

    func snapshot() -> [[String: Data]] {
        guard let text else { return [] }
        return [["public.utf8-plain-text": Data(text.utf8)]]
    }

    func restore(_ items: [[String: Data]]) {
        text = items.first?["public.utf8-plain-text"].map { String(decoding: $0, as: UTF8.self) }
        changeCount += 1
    }
}

/// A keyboard that records what it was asked to do.
final class FakeKeyboard: KeyboardActions {
    var block: ActionBlock?
    private(set) var pressed: [KeyChord] = []
    private(set) var inserted: [String] = []

    var focusIsText = false

    func check(_ app: FrontApp?) -> ActionBlock? { block }
    func focusTakesText() -> Bool { focusIsText }
    func press(_ chords: [KeyChord]) async { pressed += chords }
    func insert(_ text: String) async -> Bool {
        inserted.append(text)
        return true
    }
}

// MARK: - Command matcher

final class CommandMatcherTests: XCTestCase {
    func testDictationStartAfterWakeWordAndPoliteWords() {
        let start = CommandMatcher.dictationStart(in: "Hey Beluga, can you copy this to my clipboard? Hey George, how's the wife?")
        XCTAssertEqual(start?.kind, .copy)
        XCTAssertEqual(start?.command, "copy this to my clipboard")
        XCTAssertEqual(CommandStripper.note(from: "Hey Beluga, can you copy this to my clipboard? Buy milk.", start: start?.command ?? ""),
                       "Buy milk.")
    }

    func testTakeANoteAndCleanUpStartDictation() {
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Take a note, buy milk")?.kind, .note)
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Make a note: call Sam")?.kind, .note)
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Jot this down, call the bank")?.kind, .note)
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Clean this up and copy it, um so the meeting is Tuesday")?.kind, .cleanUp)
    }

    func testWriteStartsWritingDictation() {
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Write this down: dear Sam")?.command, "write this down")
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Beluga, type this, hello there")?.kind, .write)
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Can you write this, thanks for coming")?.kind, .write)
        XCTAssertNil(CommandMatcher.dictationStart(in: "Write a poem about cats"))
    }

    func testWriteRequestWithCopyBackGoesToTheBrain() {
        let toBeluga = "Hey Beluga, I want you to write a note to Sandra apologising for missing the party. Copy that to my clipboard."
        XCTAssertEqual(CommandMatcher.match(toBeluga), .none)
        XCTAssertEqual(CommandMatcher.match("I'd like you to draft an email to Sam, copy it to my clipboard"), .none)
        // Words to someone else are the user's own: copied as said.
        let toJohn = "Hey John I want you to write a note over to Sandra apologising for missing the party. Copy that to my clipboard."
        XCTAssertEqual(CommandMatcher.match(toJohn), .copyBack(source: .turn, command: "copy that to my clipboard"))
    }

    func testCleanUpOrChangeBeforeCopyBack() {
        XCTAssertEqual(TurnPlan.decide(final: "the meeting is Thursday, bring the slides, can you tidy that up and copy it to my clipboard",
                                       dictation: nil, lastAnswer: nil),
                       .note(.cleanUp, text: "The meeting is Thursday, bring the slides"))
        // A change only the Brain can make: it answers with the tool hint.
        XCTAssertEqual(CommandMatcher.match("the meeting is Thursday, make that sound more polite and copy it"), .none)
        XCTAssertEqual(CommandMatcher.match("the meeting is Thursday, rephrase it and copy it to my clipboard"), .none)
        // No change asked: copied as said.
        XCTAssertEqual(CommandMatcher.match("the meeting is Thursday, bring the slides, copy it"),
                       .copyBack(source: .turn, command: "copy it"))
    }

    func testCopyThisInsideASentenceIsNotDictation() {
        XCTAssertNil(CommandMatcher.dictationStart(in: "I want to copy this file to the server"))
        XCTAssertNil(CommandMatcher.dictationStart(in: "How do I copy this?"))
    }

    func testDictationEnd() {
        XCTAssertEqual(CommandMatcher.dictationEnd(in: "buy milk and eggs, done"), "done")
        XCTAssertEqual(CommandMatcher.dictationEnd(in: "buy milk. That's it."), "that's it")
        XCTAssertNil(CommandMatcher.dictationEnd(in: "done"))
        XCTAssertNil(CommandMatcher.dictationEnd(in: "buy milk"))
    }

    func testCopyBackAtTheEnd() {
        XCTAssertEqual(CommandMatcher.match("Meeting moved to Thursday, bring the slides, copy all of that"),
                       .copyBack(source: .turn, command: "copy all of that"))
        XCTAssertEqual(CommandMatcher.match("Copy your last answer"), .copyBack(source: .last, command: "copy your last answer"))
        // Nothing before the command: it means the last answer.
        XCTAssertEqual(CommandMatcher.match("Copy all of that"), .copyBack(source: .last, command: "copy all of that"))
    }

    func testCopyBackOfDictatedMessageVersusWriteRequest() {
        // The user's own words to John: copied as said.
        XCTAssertEqual(CommandMatcher.match("Hey John, I want you to write a note over to Sandra apologising for missing the party. Copy that to my clipboard."),
                       .copyBack(source: .turn, command: "copy that to my clipboard"))
        // A request for Beluga to write: the Brain writes, then copies.
        XCTAssertEqual(CommandMatcher.match("Can you write a note to Sandra apologising for missing the party, and copy it to my clipboard"), .none)
        XCTAssertEqual(TurnPlan.decide(final: "Write a note to Sandra apologising for missing the party, copy it to my clipboard",
                                       dictation: nil, lastAnswer: nil), .answer(hint: true))
    }

    func testCleanUpBeforeCopyBack() {
        let text = "So the meeting is um moved to Thursday and uh bring the slides, tidy all that up and copy it to my clipboard"
        XCTAssertEqual(CommandMatcher.match(text),
                       .copyBack(source: .turn, command: "tidy all that up and copy it to my clipboard"))
        XCTAssertEqual(TurnPlan.decide(final: text, dictation: nil, lastAnswer: nil),
                       .note(.cleanUp, text: "So the meeting is um moved to Thursday and uh bring the slides"))
        XCTAssertEqual(TurnPlan.decide(final: "Clean that up and copy it", dictation: nil, lastAnswer: "Paris is the capital."),
                       .note(.cleanUp, text: "Paris is the capital."))
    }

    func testSendIt() {
        XCTAssertEqual(CommandMatcher.match("Send it"), .keys([KeyChord.named("return")!], command: "send it"))
        XCTAssertTrue(CommandMatcher.endsWithSend("Write this, see you at 6, send it"))
        XCTAssertTrue(CommandMatcher.endsWithSend("Write this see you at 6 and send it"))
        XCTAssertFalse(CommandMatcher.endsWithSend("Write this, see you at 6"))
        XCTAssertFalse(CommandMatcher.endsWithSend("Write this, tell him I'll send it"))
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Send this, running late")?.kind, .send)
        XCTAssertEqual(TurnPlan.decide(final: "Send this, running late", dictation: nil, lastAnswer: nil), .note(.send, text: "Running late"))
        XCTAssertEqual(TurnPlan.decide(final: "Write this, see you at six, and send it", dictation: nil, lastAnswer: nil),
                       .note(.write, text: "See you at six"))
        XCTAssertTrue(KeyChord.named("return")!.isNamed(in: "type hello and send it"))
    }

    func testNoteThatStartsWithAnInstructionGoesToTheBrain() {
        XCTAssertEqual(TurnPlan.decide(final: "Copy this in all caps: Sandra you complete idiot with a brain emoji",
                                       dictation: nil, lastAnswer: nil), .answer(hint: true))
        XCTAssertEqual(TurnPlan.decide(final: "Copy this in all caps, Sandra", dictation: (.copy, "copy this"), lastAnswer: nil),
                       .answer(hint: true))
        XCTAssertEqual(TurnPlan.decide(final: "Copy this, in the meeting we agreed", dictation: nil, lastAnswer: nil),
                       .note(.copy, text: "In the meeting we agreed"))
    }

    func testStop() {
        XCTAssertEqual(CommandMatcher.match("Stop listening"), .stop(command: "stop listening"))
        XCTAssertEqual(CommandMatcher.match("Beluga, stop listening"), .stop(command: "stop listening"))
        XCTAssertEqual(CommandMatcher.match("Thanks, you can stop listening"), .stop(command: "stop listening"))
        XCTAssertEqual(CommandMatcher.match("Don't stop listening"), .none)
        XCTAssertEqual(CommandMatcher.match("Why did you stop listening"), .none)
    }

    func testOffStopsOnlyAlone() {
        XCTAssertEqual(CommandMatcher.match("Off"), .stop(command: "off"))
        XCTAssertEqual(CommandMatcher.match("Beluga, off."), .stop(command: "off"))
        XCTAssertEqual(CommandMatcher.match("Turn off"), .stop(command: "turn off"))
        XCTAssertEqual(CommandMatcher.match("OK Beluga, you can turn off"), .stop(command: "turn off"))
        XCTAssertEqual(CommandMatcher.match("Turn off the lights"), .none)
        XCTAssertEqual(CommandMatcher.match("How do I turn off"), .none)
        XCTAssertEqual(CommandMatcher.match("Leave the heating off"), .none)
        XCTAssertEqual(TurnPlan.decide(final: "Beluga, turn off", dictation: nil, lastAnswer: nil), .stop)
        XCTAssertEqual(TurnPlan.decide(final: "Turn it off", dictation: nil, lastAnswer: nil, ringing: true), .dismissTimers)
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .stop), app: nil))
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .stop), app: nil))
    }

    func testKeys() {
        let enter = KeyChord.named("return")!
        let tab = KeyChord.named("tab")!
        XCTAssertEqual(CommandMatcher.match("Press enter"), .keys([enter], command: "press enter"))
        XCTAssertEqual(CommandMatcher.match("hit tab then enter"), .keys([tab, enter], command: "hit tab then enter"))
        XCTAssertEqual(CommandMatcher.match("Select all"), .keys([KeyChord.named("cmd+a")!], command: "select all"))
        XCTAssertEqual(CommandMatcher.match("press tab tab tab tab"), .none)
        XCTAssertEqual(CommandMatcher.match("press the big red button"), .none)
    }

    func testMentionsTool() {
        XCTAssertTrue(CommandMatcher.mentionsTool("Can you copy that"))
        XCTAssertTrue(CommandMatcher.mentionsTool("type a birthday message"))
        XCTAssertFalse(CommandMatcher.mentionsTool("What's the weather like?"))
    }
}

// MARK: - Key chords

final class KeyChordTests: XCTestCase {
    func testNamedAndAliases() {
        XCTAssertEqual(KeyChord.named("enter")?.name, "return")
        XCTAssertEqual(KeyChord.named("⌘A")?.name, "cmd+a")
        XCTAssertEqual(KeyChord.named("Escape")?.keyCode, 53)
    }

    func testDangerousChordsDoNotExist() {
        XCTAssertNil(KeyChord.named("cmd+q"))
        XCTAssertNil(KeyChord.named("cmd+w"))
        XCTAssertNil(KeyChord.named("cmd+tab"))
    }

    func testIsNamed() {
        XCTAssertTrue(KeyChord.named("return")!.isNamed(in: "please press enter"))
        XCTAssertFalse(KeyChord.named("cmd+a")!.isNamed(in: "press enter"))
    }
}

// MARK: - Command stripper

final class CommandStripperTests: XCTestCase {
    func testStripsCommandInTheMiddle() {
        XCTAssertEqual(CommandStripper.strip("copy all of this", from: "Meeting moved to Thursday, copy all of this by the way, bring the slides"),
                       "Meeting moved to Thursday, bring the slides")
    }

    func testStripsCommandAtTheEnd() {
        XCTAssertEqual(CommandStripper.strip("copy all of that", from: "Meeting moved to Thursday, bring the slides, copy all of that"),
                       "Meeting moved to Thursday, bring the slides")
    }

    func testStripMissingCommand() {
        XCTAssertNil(CommandStripper.strip("copy all of that", from: "Hello there"))
    }

    func testNoteAfterStartWithoutEnd() {
        XCTAssertEqual(CommandStripper.note(from: "Take a note, buy milk and eggs, done", start: "take a note", end: "done"),
                       "Buy milk and eggs")
        XCTAssertEqual(CommandStripper.note(from: "Hey Beluga, can you copy this to my clipboard? Hey George, how's the wife?",
                                            start: "can you copy this to my clipboard"),
                       "Hey George, how's the wife?")
    }

    func testTidy() {
        XCTAssertEqual(CommandStripper.tidy(" , hello  there ,"), "Hello there")
    }
}

// MARK: - Tool line and stream

final class BrainStreamTests: XCTestCase {
    func testParseShortKeys() {
        XCTAssertEqual(ToolCall.parse(#"{"t":"copy","s":"last","command":"copy that"}"#),
                       ToolCall(tool: .copy, source: .last, command: "copy that"))
        // "c" is the change; "x" stays how to act.
        let french = ToolCall.parse(#"{"t":"type","s":"clip","c":"in French","x":"send"}"#)
        XCTAssertEqual(french?.edit, "in French")
        XCTAssertEqual(french?.change, "send")
        XCTAssertEqual(french?.summary, #"type s=clip c="in French" x=send"#)
        XCTAssertEqual(ToolCall.parse(#"{"t":"copy","s":"clip","x":"add happy birthday after each line"}"#)?.change,
                       "add happy birthday after each line")
    }

    func testParseFenceAndSingleKey() {
        XCTAssertEqual(ToolCall.parse("```json\n{\"t\":\"keys\",\"k\":\"enter\"}\n```")?.keys, ["enter"])
    }

    func testParseRejectsBadLines() {
        XCTAssertNil(ToolCall.parse("{oops"))
        XCTAssertNil(ToolCall.parse(#"{"t":"delete"}"#))
        XCTAssertNil(ToolCall.parse("Paris is the capital."))
    }

    private func run(_ pieces: [String]) -> (events: [BrainEvent], parser: BrainStreamParser) {
        var parser = BrainStreamParser()
        var events: [BrainEvent] = []
        for piece in pieces { events += parser.append(piece) }
        events += parser.finish()
        return (events, parser)
    }

    private func spoken(_ events: [BrainEvent]) -> String {
        events.compactMap { event -> String? in
            if case .speak(let sentences) = event { return sentences.joined(separator: " ") }
            return nil
        }.joined(separator: " ")
    }

    func testNormalAnswerIsSpoken() {
        let result = run(["Par", "is is the capital of France. ", "It is big."])
        XCTAssertFalse(result.events.contains { if case .tool = $0 { return true } else { return false } })
        XCTAssertTrue(spoken(result.events).contains("Paris is the capital of France."))
        XCTAssertTrue(spoken(result.events).contains("It is big."))
        XCTAssertEqual(result.parser.bodyText, "")
    }

    func testToolReplyIsNotSpoken() {
        let result = run([#"{"t":"copy","s":"none"}"#, "\nCopied.\n---\nHappy birth", "day!"])
        XCTAssertEqual(result.events.first, .tool(ToolCall(tool: .copy, source: .none)))
        XCTAssertEqual(spoken(result.events), "Copied.")
        XCTAssertEqual(result.parser.spokenText, "Copied.")
        XCTAssertEqual(result.parser.bodyText, "Happy birthday!")
    }

    func testEveryLineAfterAToolIsSpokenAsWritten() {
        let long = run([#"{"t":"copy","s":"none"}"#, "\nI copied your note.\nAnything else?\n---\nBuy milk."])
        XCTAssertEqual(spoken(long.events), "I copied your note. Anything else?")
        XCTAssertEqual(long.parser.bodyText, "Buy milk.")
        let silent = run([#"{"t":"type","s":"none","e":"✍️"}"#, "\n---\nOn my way."])
        XCTAssertEqual(spoken(silent.events), "")
        XCTAssertEqual(silent.parser.bodyText, "On my way.")
    }

    func testToolLineOnly() {
        let result = run([#"{"t":"stop"}"#])
        XCTAssertEqual(result.events, [.tool(ToolCall(tool: .stop))])
    }

    func testTextBlockWithoutToolLineIsNotSpoken() {
        let result = run(["Here you go.\nCopied.\n-", "--\nHappy birthday Sam!"])
        XCTAssertEqual(spoken(result.events), "Here you go. Copied.")
        XCTAssertEqual(result.parser.bodyText, "Happy birthday Sam!")
    }

    func testBadToolLine() {
        let result = run(["{oops\n", "Sorry."])
        XCTAssertEqual(result.events.first, .badTool("{oops"))
        XCTAssertEqual(spoken(result.events), "Sorry.")
    }

    func testJSONReply() {
        // Pieces split anywhere, an escaped quote and a \u escape in "say".
        let result = run([#"{"do":{"t":"type","s":"none","w":"Say \"hi\""}"#, #","say":"✍️ Done, "#, #"I typed it \u00e9."}"#])
        XCTAssertEqual(result.events.first, .tool(ToolCall.parse(#"{"t":"type","s":"none","w":"Say \"hi\""}"#)!))
        XCTAssertEqual(ToolCall.parse(#"{"t":"type","s":"none","w":"Say \"hi\""}"#)?.text, #"Say "hi""#)
        XCTAssertEqual(spoken(result.events), "✍️ Done, I typed it é.")
        XCTAssertEqual(result.parser.spokenText, "✍️ Done, I typed it é.")

        let answer = run([#"{"say":"Paris is the capital of France. It is big."}"#])
        XCTAssertEqual(spoken(answer.events), "Paris is the capital of France. It is big.")
        XCTAssertFalse(answer.events.contains { if case .tool = $0 { return true }; return false })

        let wait = run([#"{"wait":"👀"}"#])
        XCTAssertEqual(spoken(wait.events), "👀")
        XCTAssertEqual(wait.parser.spokenText, "")
    }

    func testTextMarkerOnTheReplyLine() {
        let result = run([#"{"t":"type","s":"none","x":"send"}"#, "\n✍️ --- Running ten", " minutes late."])
        XCTAssertEqual(spoken(result.events), "✍️")
        XCTAssertEqual(result.parser.bodyText, "Running ten minutes late.")
    }

    func testToolLineIsNeverSpoken() {
        // On the same line as the words.
        var result = run([#"{"t":"history","q":"Tokyo"} The capital"#, " of Japan is Tokyo."])
        XCTAssertEqual(result.events.first, .tool(ToolCall.parse(#"{"t":"history","q":"Tokyo"}"#)!))
        XCTAssertEqual(spoken(result.events), "The capital of Japan is Tokyo.")
        // After the words.
        result = run(["Tokyo.\n", #"{"t":"go","q":"Japan"}"#, "\nDone."])
        XCTAssertEqual(spoken(result.events), "Tokyo. Done.")
        XCTAssertTrue(result.events.contains(.tool(ToolCall.parse(#"{"t":"go","q":"Japan"}"#)!)))
        // A second line after a tool line.
        result = run([#"{"t":"stop"}"#, "\n", #"{"t":"oops"}"#, "\nBye."])
        XCTAssertEqual(spoken(result.events), "Bye.")
        XCTAssertTrue(result.events.contains(.badTool(#"{"t":"oops"}"#)))
    }
}

// MARK: - Validation and plans

final class ToolRunnerTests: XCTestCase {
    func testKeysMustBeNamedAndAllowed() {
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .keys, keys: ["return"]), app: nil))
        XCTAssertNil(ToolRunner.validate(ToolCall(tool: .keys, keys: ["cmd+q"]), app: nil))
        let terminal = FrontApp(pid: 1, bundleID: "com.apple.Terminal", name: "Terminal")
        XCTAssertNil(ToolRunner.validate(ToolCall(tool: .keys, keys: ["tab", "return"]), app: terminal))
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .keys, keys: ["return"]), app: terminal))
    }

    func testEmojiIsAlwaysAllowed() {
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .emoji, emoji: "🔥"), app: nil))
    }

    func testCopiedNote() {
        XCTAssertEqual(ToolRunner.copiedNote("one"), "copied 1 word to the clipboard")
        XCTAssertEqual(ToolRunner.copiedNote("buy milk now"), "copied 3 words to the clipboard")
    }

    func testPlans() {
        XCTAssertEqual(TurnPlan.decide(final: "What's the weather?", dictation: nil, lastAnswer: nil), .answer(hint: false))
        XCTAssertEqual(TurnPlan.decide(final: "I want to copy this file to the server", dictation: nil, lastAnswer: nil), .answer(hint: true))
        XCTAssertEqual(TurnPlan.decide(final: "Take a note, buy milk, done", dictation: nil, lastAnswer: nil), .note(.note, text: "Buy milk"))
        XCTAssertEqual(TurnPlan.decide(final: "Write this down, dear Sam", dictation: nil, lastAnswer: nil), .note(.write, text: "Dear Sam"))
        XCTAssertEqual(TurnPlan.decide(final: "Take a note buy milk", dictation: (.copy, "take a note"), lastAnswer: nil), .note(.copy, text: "Buy milk"))
        XCTAssertEqual(TurnPlan.decide(final: "Copy all of that", dictation: nil, lastAnswer: "Paris is the capital."),
                       .copyBack(source: .last, text: "Paris is the capital."))
        XCTAssertEqual(TurnPlan.decide(final: "Bring the slides, copy all of that", dictation: nil, lastAnswer: nil),
                       .copyBack(source: .turn, text: "Bring the slides"))
        XCTAssertEqual(TurnPlan.decide(final: "Stop listening", dictation: nil, lastAnswer: nil), .stop)
        XCTAssertEqual(TurnPlan.decide(final: "Press enter", dictation: nil, lastAnswer: nil), .keys([KeyChord.named("return")!]))
    }

    func testNoteLooksFinished() {
        XCTAssertTrue(ConversationEngine.noteLooksFinished("Buy milk."))
        XCTAssertFalse(ConversationEngine.noteLooksFinished("Buy milk"))
    }

    func testHistoryWithoutToolNote() {
        XCTAssertEqual(HistoryStore.withoutToolNote("Copied. (copied 3 words to the clipboard)"), "Copied.")
        XCTAssertEqual(HistoryStore.withoutToolNote("Done."), "Done.")
    }

    // MARK: App targets

    func testAppToolNeedsTheAppNamed() {
        let call = ToolCall.parse(#"{"t":"app","a":"VS Code","x":"open"}"#)!
        XCTAssertEqual(call.tool, .app)
        XCTAssertEqual(call.appName, "VS Code")
        XCTAssertNotNil(ToolRunner.validate(call, app: nil))
        XCTAssertNotNil(ToolRunner.validate(call, app: nil))
    }

    func testAppActions() {
        XCTAssertEqual(AppTargets.action("send"), .send)
        XCTAssertEqual(AppTargets.action("OPEN"), .open)
        XCTAssertEqual(AppTargets.action(""), .write)
        XCTAssertTrue(AppTargets.isNamed("Claude Code", in: "write this in Claude Code please"))
        XCTAssertFalse(AppTargets.isNamed("Notes", in: "take a note"))
    }

    // MARK: Action log

    func testFollowUpWords() {
        XCTAssertTrue(ActionLog.isFollowUp("a bit more formal"))
        XCTAssertTrue(ActionLog.isFollowUp("Beluga, make it shorter"))
        XCTAssertTrue(ActionLog.isFollowUp("add that I'll be late"))
        XCTAssertFalse(ActionLog.isFollowUp("what's the weather"))
        XCTAssertFalse(ActionLog.isFollowUp("tell me more about tea"))
    }

    func testActionLogKeepsTenMinutes() {
        var log = ActionLog()
        let start = Date()
        log.add(ActionLog.Entry(kind: .copied, text: "hi", date: start, changeCount: 3))
        XCTAssertEqual(log.last(now: start.addingTimeInterval(60))?.text, "hi")
        XCTAssertNil(log.last(now: start.addingTimeInterval(11 * 60)))
        let hint = ActionLog.hint(log.entries[0], now: start.addingTimeInterval(30))
        XCTAssertTrue(hint.contains("copied to the clipboard 30 s ago"))
        XCTAssertTrue(hint.contains("\"t\":\"copy\""))
    }

    // MARK: Go

    func testGoLinksAndSearches() {
        XCTAssertEqual(GoTargets.link("google.com")?.absoluteString, "https://google.com")
        XCTAssertEqual(GoTargets.link("https://bbc.co.uk/news")?.host, "bbc.co.uk")
        XCTAssertNil(GoTargets.link("flights to cyprus"))
        XCTAssertEqual(GoTargets.search("flights to Cyprus")?.absoluteString, "https://www.google.com/search?q=flights%20to%20Cyprus")
    }

    func testGoNeedsTheUsersWords() {
        let chrome = ToolCall.parse(#"{"t":"go","a":"Chrome"}"#)!
        XCTAssertNotNil(ToolRunner.validate(chrome, app: nil))
        let site = ToolCall.parse(#"{"t":"go","u":"google.com"}"#)!
        XCTAssertNotNil(ToolRunner.validate(site, app: nil))
        let search = ToolCall.parse(#"{"t":"go","q":"flights to Cyprus"}"#)!
        XCTAssertNotNil(ToolRunner.validate(search, app: nil))
    }
}

extension ToolRunnerTests {
    func testOnlyKeysAreChecked() {
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .copy, source: .clip), app: nil))
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .stop), app: nil))
        XCTAssertNil(ToolRunner.validate(ToolCall(tool: .keys, keys: ["return", "return", "return", "return"]), app: nil))
        XCTAssertNil(ToolRunner.validate(ToolCall(tool: .keys, keys: ["nope"]), app: nil))
    }

    // MARK: - JSON reply

    private func feedReply(_ text: String) -> [ReplyJSON.Output] {
        var reader = ReplyJSON()
        return text.compactMap { reader.feed($0) }
    }

    func testReplyJSONSayToolAndWait() {
        let said = feedReply(#"{"do":{"t":"copy","w":"a \"b\""},"say":"Hi\u00e9!"}"#)
        XCTAssertEqual(said.first, .tool(#"{"t":"copy","w":"a \"b\""}"#))
        XCTAssertEqual(said.dropFirst().map { if case .said(let t) = $0 { return t } else { return "?" } }.joined(), "Hié!")
        XCTAssertEqual(feedReply(#"{"wait":"👀"}"#), [.wait("👀")])
    }

    func testGrammarIsEscapedGBNF() {
        let grammar = ToolPrompts.grammar
        XCTAssertTrue(grammar.contains(#"wait ::= "{\"wait\":" sp string "}""#))
        XCTAssertTrue(grammar.contains(#"char ::= [^"\\\x7F\x00-\x1F]"#))
        XCTAssertFalse(grammar.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" || $0.value == 0x7F })
    }
}

// MARK: - Situation

final class SituationTests: XCTestCase {
    func testSituationLine() {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 14; parts.hour = 4; parts.minute = 57
        let now = Calendar.current.date(from: parts)!
        XCTAssertEqual(Situation.text(now: now, appName: "Chrome", window: "GitHub", selected: true, timers: "Tea at 05:00, in 3 min"),
                       #"(Now Mon 04:57; front app Chrome ("GitHub"); text is selected; timers: Tea at 05:00, in 3 min.)"#)
        XCTAssertEqual(Situation.text(now: now, appName: nil, window: nil, selected: false, timers: ""), "(Now Mon 04:57; no timers.)")
        XCTAssertEqual(Situation.text(now: now, appName: nil, window: nil, selected: false, clipboardWords: 12, timers: ""),
                       "(Now Mon 04:57; clipboard has text (12 words); no timers.)")
    }
}

final class AnswerGrammarTests: XCTestCase {
    func testEndOfTurnGrammarHasNoWait() {
        XCTAssertTrue(ToolPrompts.grammar.contains("root ::= wait | answer"))
        XCTAssertTrue(ToolPrompts.answerGrammar.contains("root ::= answer\n"))
        XCTAssertFalse(ToolPrompts.answerGrammar.contains("root ::= wait"))
    }
}

final class ClipHintTests: XCTestCase {
    func testClipHintNamesTheToolTheWordsSay() {
        XCTAssertEqual(ToolPrompts.clipVerb(["type", "my", "clipboard"]), "type")
        XCTAssertEqual(ToolPrompts.clipVerb(["copy", "what", "i", "copied"]), "copy")
        XCTAssertNil(ToolPrompts.clipVerb(["what", "did", "i", "copy?"]))
        XCTAssertTrue(ToolPrompts.clipHint(words: 6, verb: "type").contains(#"{"do":{"t":"type","s":"clip","c":"…"},"say":"✍️"}"#))
    }

    func testCardHintShowsTheReadLine() {
        XCTAssertTrue(ToolPrompts.cardHint("#2 clipboard", number: 2).contains(#"{"do":{"t":"read","b":2,"q":"search words"},"say":""}"#))
    }
}

final class KeysNamedTests: XCTestCase {
    func testKeysMustBeNamedInTheUsersWords() {
        let enter = ToolCall.parse(#"{"t":"keys","k":["return"]}"#)!
        XCTAssertNotNil(ToolRunner.validate(enter, app: nil, words: "Press enter."))
        XCTAssertNotNil(ToolRunner.validate(enter, app: nil, words: "OK, send it."))
        XCTAssertNil(ToolRunner.validate(enter, app: nil, words: "What's the weather?"))
        let selectAll = ToolCall.parse(#"{"t":"keys","k":["cmd+a"]}"#)!
        XCTAssertNotNil(ToolRunner.validate(selectAll, app: nil, words: "Select all."))
        XCTAssertNil(ToolRunner.validate(selectAll, app: nil, words: "Delete everything."))
    }
}

final class CopyHintTests: XCTestCase {
    func testCopyWordGivesTheCopyLine() {
        XCTAssertTrue(ToolPrompts.copyHint(["write", "a", "poem", "and", "copy", "it"])?.contains(#""t":"copy""#) == true)
        XCTAssertNil(ToolPrompts.copyHint(["write", "a", "poem"]))
    }

    func testNoteHintShowsTheWholeReply() {
        XCTAssertTrue(ToolPrompts.noteHint("buy milk", type: false, send: false, cleanUp: true).contains(#"{"do":{"t":"copy""#))
    }
}

final class SafetyFixTests: XCTestCase {
    func testReturnOnlyWhenTheUserAsks() {
        XCTAssertFalse(KeyChord.userAsksToSend("Yeah, do it."))
        XCTAssertFalse(KeyChord.userAsksToSend("Can you write a message that would be a prompt to fix that?"))
        XCTAssertTrue(KeyChord.userAsksToSend("Write hi to Sam and send it."))
        XCTAssertTrue(KeyChord.userAsksToSend("Post that."))
        XCTAssertTrue(KeyChord.userAsksToSend("Type hello and press enter."))
    }

    func testThatAfterAnEditWordMeansTheThingOnScreen() {
        XCTAssertTrue(ThisContext.mentioned(in: "Beluga, edit that to be more professional."))
        XCTAssertTrue(ThisContext.mentioned(in: "Look at the current text box, can you select all of that and clear it?"))
        XCTAssertTrue(ThisContext.mentioned(in: "Clear it."))
        XCTAssertFalse(ThisContext.mentioned(in: "What's the capital of Australia?"))
        XCTAssertFalse(ThisContext.mentioned(in: "I think that we should go."))
        XCTAssertTrue(ThisContext.asksToEdit("Clear the box."))
    }
}

// MARK: - Typing guards

final class TypingGuardTests: XCTestCase {
    private let window = ThisContext(kind: .window, app: "Claude", text: "Line one\nLine two\nLine three")

    /// Live bug (2026-12-14): "send crack on to this" got "w":"Krakon" with
    /// "s":"this", and code typed the whole Claude window instead.
    func testBrainTextWinsOverThis() {
        let found = ToolRunner.thisText(tool: .type, body: "Krakon", this: window)
        XCTAssertEqual(found.text, "Krakon")
        XCTAssertNil(found.refusal)
    }

    func testWindowWordsAreNeverTyped() {
        for kind: ThisContext.Kind in [.window, .tab, .terminal, .files] {
            let this = ThisContext(kind: kind, app: "Claude", text: "Lots of words")
            let found = ToolRunner.thisText(tool: .type, body: "", this: this)
            XCTAssertNil(found.text, "\(kind)")
            XCTAssertNotNil(found.refusal)
        }
    }

    func testSelectionAndBoxCanBeTypedOver() {
        for kind: ThisContext.Kind in [.selection, .box, .lastAnswer] {
            let this = ThisContext(kind: kind, app: "TextEdit", text: "hello there")
            XCTAssertEqual(ToolRunner.thisText(tool: .type, body: "", this: this).text, "hello there")
        }
    }

    func testWindowWordsCanStillBeCopied() {
        XCTAssertEqual(ToolRunner.thisText(tool: .copy, body: "", this: window).text, window.text)
    }

    func testNothingFound() {
        XCTAssertEqual(ToolRunner.thisText(tool: .type, body: "  ", this: nil).refusal, "Nothing is selected.")
    }

    func testLongTextIsCopiedNotTyped() {
        let long = String(repeating: "word ", count: 1_000)
        XCTAssertNotNil(ToolRunner.copyInsteadOfTyping(long, inTerminal: false))
        XCTAssertNil(ToolRunner.copyInsteadOfTyping("Krakon", inTerminal: false))
        XCTAssertNil(ToolRunner.copyInsteadOfTyping("Dear Sam,\n\nSee you at six.", inTerminal: false))
    }

    func testSeveralLinesAreNeverTypedInATerminal() {
        XCTAssertNotNil(ToolRunner.copyInsteadOfTyping("ls\nrm -rf build", inTerminal: true))
        XCTAssertNil(ToolRunner.copyInsteadOfTyping("ls -la", inTerminal: true))
    }
}
