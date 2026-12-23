import XCTest
@testable import VoiceAssistantLibrary

// MARK: - Command matcher

final class CommandMatcherTests: XCTestCase {
    func testDictationStart() {
        for text in ["Hey Beluga, can you copy this to my clipboard? Hey George", "Take a note, buy milk", "Jot this down, call the bank",
                     "Clean this up and copy it, um so the meeting is Tuesday", "Beluga, type this, hello there", "Send this, running late"] {
            XCTAssertEqual(CommandMatcher.match(text), .dictation(hasWords: true), text)
        }
        XCTAssertEqual(CommandMatcher.match("Take a note"), .dictation(hasWords: false))
        XCTAssertEqual(CommandMatcher.dictationStart(in: "Can you write this, thanks for coming"), ["thanks", "for", "coming"])
        for text in ["Write a poem about cats", "I want to copy this file to the server", "How do I copy this?"] {
            XCTAssertNil(CommandMatcher.dictationStart(in: text), text)
        }
    }

    func testDictationEnds() {
        XCTAssertTrue(CommandMatcher.dictationEnds(in: "buy milk and eggs, done"))
        XCTAssertTrue(CommandMatcher.dictationEnds(in: "buy milk. That's it."))
        XCTAssertTrue(CommandMatcher.dictationEnds(in: "Write this, see you at 6, send it"))
        XCTAssertTrue(CommandMatcher.dictationEnds(in: "Write this see you at 6 and send it"))
        XCTAssertFalse(CommandMatcher.dictationEnds(in: "Write this, tell him I'll send it"))
        XCTAssertFalse(CommandMatcher.dictationEnds(in: "done"))
        XCTAssertFalse(CommandMatcher.dictationEnds(in: "buy milk"))
    }

    func testFinishedCommandsEndTheTurn() {
        for text in ["Bring the slides, copy all of that", "Copy your last answer", "Beluga, stop listening", "Thanks, you can stop listening",
                     "Press enter", "hit tab then enter", "Select all", "Send it", "Undo"] {
            XCTAssertEqual(CommandMatcher.match(text), .endsTurn, text)
        }
        // "Turn off" may go on ("…the lights"): the Brain decides.
        for text in ["What's the weather like?", "Don't stop listening", "Why did you stop listening", "press the big red button",
                     "Turn off", "How do I copy it", "Beluga"] {
            XCTAssertEqual(CommandMatcher.match(text), .none, text)
        }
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
        for chord in ["cmd+q", "cmd+w", "cmd+tab", "alt+1"] { XCTAssertNil(KeyChord.named(chord)) }
    }

    func testReturnNeedsTheUsersOwnWords() {
        for words in ["Type hello and send it", "Post that", "Press enter", "Submit it"] { XCTAssertTrue(KeyChord.userAsksToSend(words), words) }
        for words in ["Yeah, do it.", "Type hello", "Write it down"] { XCTAssertFalse(KeyChord.userAsksToSend(words), words) }
    }
}

// MARK: - Places

final class PlaceTests: XCTestCase {
    private func place(_ json: String) -> Place? {
        Place.parse(try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed))
    }

    func testParse() {
        XCTAssertEqual(place(#""clipboard""#), Place(.clipboard))
        XCTAssertEqual(place(#"{"app":"Chrome","tab":"Wikipedia","box":"search"}"#), Place(app: "Chrome", tab: .named("Wikipedia"), box: "search"))
        XCTAssertEqual(place(#"{"tab":3}"#)?.tab, .number(3))
        XCTAssertEqual(place(#"{"tab":"next"}"#)?.tab, .next)
        XCTAssertEqual(place(#"{"file":"todo.txt","at":"end"}"#), Place(.end, file: "todo.txt"))
        XCTAssertNil(place(#""nowhere""#))
        XCTAssertNil(place("{}"))
    }

    func testOnlyAnAppIsAHandOver() {
        XCTAssertTrue(Place(app: "Claude").isHandOver)
        XCTAssertFalse(Place(.cursor, app: "Claude").isHandOver)
        XCTAssertFalse(Place(app: "Chrome", box: "search").isHandOver)
    }

    func testBoxLabelsMatchWhole() {
        let form = ["First name", "Last name", "E-mail address *", "Message body", "Search Wikipedia"]
        XCTAssertNil(PlaceName.box("name", in: form), "Two boxes could be meant")
        XCTAssertEqual(PlaceName.box("the last name box", in: form), 1)
        XCTAssertEqual(PlaceName.box("email", in: form), 2)
        XCTAssertEqual(PlaceName.box("message", in: form), 3)
        XCTAssertEqual(PlaceName.box("search", in: form), 4)
        XCTAssertNil(PlaceName.box("notes", in: form))
        XCTAssertNil(PlaceName.box("name", in: ["Username"]))
    }

    func testTitles() {
        let titles = ["Inbox (3) - Gmail", "Budget - Google Sheets", "BBC News - Home"]
        XCTAssertEqual(PlaceName.title("Sheets", in: titles), 1)
        XCTAssertEqual(PlaceName.title("bbc news", in: titles), 2)
        XCTAssertNil(PlaceName.title("Wikipedia", in: titles))
    }
}

// MARK: - The Brain's reply

final class BrainStreamTests: XCTestCase {
    /// Feeds a reply a few characters at a time.
    private func read(_ reply: String) -> (events: [BrainEvent], parser: BrainStreamParser) {
        var parser = BrainStreamParser()
        var events: [BrainEvent] = []
        var rest = Substring(reply)
        while !rest.isEmpty {
            events += parser.append(String(rest.prefix(3)))
            rest = rest.dropFirst(3)
        }
        return (events + parser.finish(), parser)
    }

    private func spoken(_ events: [BrainEvent]) -> String {
        events.compactMap { if case .speak(let sentences) = $0 { return sentences.joined(separator: " ") } else { return nil } }.joined(separator: " ")
    }

    private func tools(_ events: [BrainEvent]) -> [ToolCall] {
        events.compactMap { if case .tool(let call) = $0 { return call } else { return nil } }
    }

    func testAnswer() {
        let reply = read(#"{"kind":"answer","say":"Say \"hi\". It's caf\u00e9 \ud83d\udc4d time."}"#)
        XCTAssertEqual(reply.parser.kind, "answer")
        XCTAssertEqual(reply.parser.spokenText, "Say \"hi\". It's café 👍 time.")
        XCTAssertEqual(tools(reply.events), [])
    }

    func testToolsInOrderWithSteps() {
        let reply = read(#"{"kind":"steps","steps":["type it","send it"],"do":[{"t":"put","w":"A } \"b\" ]","to":"cursor"},{"t":"send"}],"say":"📨"}"#)
        XCTAssertEqual(tools(reply.events).map(\.tool), [.put, .send])
        XCTAssertEqual(tools(reply.events).first?.words, "A } \"b\" ]")
        XCTAssertTrue(reply.events.contains(.steps(#"["type it","send it"]"#)))
        XCTAssertEqual(reply.parser.spokenText, "📨")
    }

    func testOneToolWithNoList() {
        XCTAssertEqual(tools(read(#"{"do":{"t":"stop"},"say":"Bye."}"#).events).map(\.tool), [.stop])
    }

    func testPlainWordsAreSpoken() {
        XCTAssertEqual(spoken(read("Paris is the capital. It's lovely.").events), "Paris is the capital. It's lovely.")
    }

    func testBadToolsAreReported() {
        XCTAssertTrue(read(#"{"kind":"act","do":[{"t":"fly"}],"say":"👍"}"#).events.contains(.badTool(#"{"t":"fly"}"#)))
        XCTAssertTrue(read(#"{"kind":"act","do":[{"t":"put","w":"Hi"#).events.contains { if case .badTool = $0 { return true } else { return false } })
    }

    func testToolFields() throws {
        let data = try XCTUnwrap(ToolCall.parse(#"{"t":"data","w":{"subject":"Lunch","body":"At noon."},"to":"form"}"#))
        XCTAssertEqual(data.values.map(\.box), ["subject", "body"], "In the order written")
        XCTAssertEqual(data.to, [Place(.form)])
        let put = try XCTUnwrap(ToolCall.parse(#"{"t":"put","from":["selection",{"tab":"BBC"}],"change":"shorter","to":["clipboard","cursor"]}"#))
        XCTAssertEqual(put.from.count, 2)
        XCTAssertEqual(put.to, [Place(.clipboard), Place(.cursor)])
        XCTAssertEqual(ToolCall.parse(#"{"t":"timer","in":"40 min","l":"Tea"}"#)?.seconds, 2400)
        XCTAssertEqual(ToolCall.parse(#"{"t":"timer","in":"2 h"}"#)?.seconds, 7200)
        XCTAssertEqual(ToolCall.parse(#"{"t":"timer","at":"18:00"}"#)?.at, "18:00")
        XCTAssertEqual(ToolCall.parse(#"{"t":"search","in":"eBay","q":"boots"}"#)?.site, "eBay")
        XCTAssertEqual(ToolCall.parse(#"{"t":"put","w":"","to":"box"}"#)?.words, "")
        for bad in [#"{"t":"put","w":"Hi"}"#, #"{"t":"put","to":"cursor"}"#, #"{"t":"timer"}"#, #"{"t":"read"}"#, "nope"] {
            XCTAssertNil(ToolCall.parse(bad), bad)
        }
        XCTAssertTrue(try XCTUnwrap(ToolCall.parse(#"{"t":"read","from":"page"}"#)).isLookup)
        XCTAssertFalse(put.isLookup)
    }
}

// MARK: - Prompt and grammar

final class BrainPromptTests: XCTestCase {
    func testTheUsersInstructionIsBetweenTheRulesAndTheExamples() {
        let prompt = SystemPrompts.brain("  Be brief. ")
        XCTAssertTrue(prompt.hasPrefix("Reply only with one JSON object"))
        XCTAssertTrue(prompt.contains("\n\nBe brief.\n\nEXAMPLES"))
        XCTAssertTrue(prompt.hasSuffix(BrainPrompt.examples))
    }

    func testOnlyPauseChecksMayWait() {
        XCTAssertTrue(BrainPrompt.grammar.contains(#""\"wait\"""#))
        XCTAssertFalse(BrainPrompt.answerGrammar.contains("wait"))
        XCTAssertFalse(BrainPrompt.grammar.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" }, "Escapes stay escapes")
    }

    /// Every example in the prompt is a reply the app can run.
    func testEveryExampleCanBeRead() {
        var count = 0
        for line in BrainPrompt.examples.components(separatedBy: "\n") where line.hasPrefix("(Now:") {
            guard let arrow = line.range(of: " → {") else { continue }
            count += 1
            var parser = BrainStreamParser()
            let events = parser.append(String(line[line.index(before: arrow.upperBound)...])) + parser.finish()
            XCTAssertFalse(events.contains { if case .badTool = $0 { return true } else { return false } }, line)
            XCTAssertFalse(parser.kind.isEmpty, line)
        }
        XCTAssertGreaterThan(count, 200)
    }

    func testCodeLines() {
        XCTAssertEqual(ToolPrompts.code("no tab called Gmail."), "(Code: no tab called Gmail.)")
        XCTAssertEqual(ToolPrompts.code(#"clipboard: "Hi""#), #"(Code: clipboard: "Hi")"#)
        XCTAssertEqual(ToolPrompts.code("that time is 18:00"), "(Code: that time is 18:00.)")
    }

    func testClockHint() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 13))!
        XCTAssertEqual(ToolPrompts.clockHint("Remind me at six to call Mum", answering: false, now: now), "(Code: that time is 18:00.)")
        XCTAssertEqual(ToolPrompts.clockHint("At six", answering: true, now: now), "(Code: that time is 18:00.)")
        XCTAssertNil(ToolPrompts.clockHint("Type see you at six", answering: false, now: now))
        XCTAssertNil(ToolPrompts.clockHint("Set a timer for five minutes", answering: false, now: now))
    }
}

// MARK: - Now line

final class NowLineTests: XCTestCase {
    private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 14, minute: 5))!

    private func line(_ screen: Screen, _ clipboard: ClipboardRead = .empty, timers: [TimerItem] = [], ringing: [TimerItem] = []) -> String {
        NowLine.text(screen, clipboard: clipboard, timers: timers, ringing: ringing, now: now)
    }

    // The wording the golden suite tests (app/eval/golden-app.ts).
    func testScreens() {
        var slack = Screen(app: "Slack", window: "Sam (DM) - Acme")
        slack.boxes = ["Message Sam"]
        slack.cursor = TextBox(label: "Message Sam")
        XCTAssertEqual(line(slack, .text("one two three")),
                       #"Slack, "Sam (DM) - Acme". Cursor in the empty "Message Sam" box. Clipboard: 3 words. It's Wed 14:05."#)
        var mail = Screen(app: "Mail", window: "New Message")
        mail.boxes = ["To", "Cc", "Subject", "Message body"]
        mail.cursor = TextBox(label: "To")
        XCTAssertEqual(line(mail), #"Mail, "New Message", a form: To, Cc, Subject, Message body. Cursor in To, which is empty. Clipboard: empty. It's Wed 14:05."#)
        var page = Screen(app: "Chrome", window: "Tomatoes")
        XCTAssertEqual(line(page), #"Chrome, "Tomatoes". Nothing selected, no box has the cursor. Clipboard: empty. It's Wed 14:05."#)
        page.selection = .init(words: 14, isInBox: false)
        XCTAssertTrue(line(page).contains("14 words selected on the page, not in a box."))
        page.selection = .init(words: 1, isInBox: true)
        XCTAssertTrue(line(page).contains("1 word selected in a box."))
        var finder = Screen(app: "Finder", window: "Downloads")
        XCTAssertTrue(line(finder).hasPrefix(#"Finder, "Downloads". Nothing selected. "#))
        finder.selectedFiles = ["budget.pdf"]
        XCTAssertTrue(line(finder, .concealed).hasPrefix(#"Finder, "Downloads". A file "budget.pdf" selected. Clipboard: private."#))
    }

    func testTimers() {
        let tea = TimerItem(kind: .timer, label: "Tea", fireDate: now.addingTimeInterval(250))
        let call = TimerItem(kind: .reminder, label: "Call Mum", fireDate: now.addingTimeInterval(55 * 60))
        XCTAssertTrue(line(Screen(app: "Notes"), timers: [tea, call]).hasSuffix("It's Wed 14:05. Timers: tea, 4 min left; call Mum, at 15:00."))
        XCTAssertTrue(line(Screen(app: "Notes"), ringing: [tea]).hasSuffix("The tea timer is ringing."))
        let plain = TimerItem(kind: .timer, label: "Timer", fireDate: now)
        XCTAssertTrue(line(Screen(app: "Notes"), ringing: [plain]).hasSuffix("The timer is ringing."))
    }

    func testJustSaid() {
        XCTAssertEqual(NowLine.justSaid("Lima", before: nil), #" You just said "Lima"."#)
        XCTAssertEqual(NowLine.justSaid("B", before: "A"), #" You said "A", then "B"."#)
        XCTAssertEqual(NowLine.justSaid("When? ⏰", before: "A"), #" You just asked "When?"."#)
        XCTAssertEqual(NowLine.justSaid("✍️", before: "A"), "", "An emoji is nothing to copy")
    }

    func testNamedApp() {
        var screen = Screen(app: "Notes")
        screen.openApps = ["Notes", "Slack", "Google Chrome", "Mail"]
        XCTAssertEqual(NowLine.named(in: "Put it in Slack", screen: screen), " Slack is open.")
        XCTAssertEqual(NowLine.named(in: "Open Chrome", screen: screen), " Chrome is open.")
        XCTAssertEqual(NowLine.named(in: "Check the mail", screen: screen), "", "An everyday word")
        XCTAssertEqual(NowLine.named(in: "Paste it in Mail", screen: screen), " Mail is open.")
        XCTAssertEqual(NowLine.named(in: "Type hello", screen: screen), "")
    }
}

// MARK: - Grammar and history

final class GrammarTests: XCTestCase {
    func testInklingGrammarAllowsItsHeader() {
        func root(_ model: String) -> String {
            let body = OpenAICompatibleClient.chatBody(model: model, messages: [], system: nil, stream: true, jsonSchema: nil, temperature: nil, maxTokens: nil, grammar: BrainPrompt.grammar)
            return String((body["grammar"] as! String).prefix { $0 != "\n" })
        }
        let inkling = "ggml-org/Inkling-2-Mini-GGUF:Q4_K_M"
        XCTAssertTrue(root(inkling).hasPrefix(#"root ::= "<|message_model|><|content_text|>" ( "{""#))
        XCTAssertEqual(root("gemma-4-E4B-it"), String(BrainPrompt.grammar.prefix { $0 != "\n" }))
        XCTAssertEqual(OpenAICompatibleClient.grammar(BrainPrompt.grammar, for: inkling).split(separator: "\n").dropFirst(),
                       BrainPrompt.grammar.split(separator: "\n").dropFirst(), "Only the first rule changes")
    }

    func testNoteLooksFinished() {
        XCTAssertTrue(ConversationEngine.noteLooksFinished("Buy milk."))
        XCTAssertFalse(ConversationEngine.noteLooksFinished("Buy milk"))
    }

    func testHistoryWithoutToolNote() {
        XCTAssertEqual(HistoryStore.withoutToolNote("📋 (copied 3 words)"), "📋")
        XCTAssertEqual(HistoryStore.withoutToolNote("Done."), "Done.")
    }
}
