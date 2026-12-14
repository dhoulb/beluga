import XCTest
@testable import VoiceAssistantLibrary

final class LookupTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func entries() -> [HistoryEntry] {
        // Newest first, like HistoryStore.
        [
            HistoryEntry(date: now.addingTimeInterval(-60), heard: "What's the weather tomorrow?", answer: "Sunny."),
            HistoryEntry(date: now.addingTimeInterval(-120), heard: "I want to plant blueberries in the garden", answer: "They like acid soil."),
            HistoryEntry(date: now.addingTimeInterval(-180), heard: "Tell me a joke", answer: "Why did the scarecrow win an award?"),
            HistoryEntry(date: now.addingTimeInterval(-7200), heard: "Capital of France?", answer: "Paris."),
        ]
    }

    func testRecallPhrase() {
        XCTAssertEqual(CommandMatcher.recallQuery(in: "What was I just saying about blueberries?"), "blueberries")
        XCTAssertEqual(CommandMatcher.recallQuery(in: "Beluga, what did I say about the garden earlier?"), "the garden")
        XCTAssertNil(CommandMatcher.recallQuery(in: "What do you know about blueberries?"))
        XCTAssertEqual(TurnPlan.decide(final: "What was I saying about blueberries?", dictation: nil, lastAnswer: nil),
                       .recall(query: "blueberries"))
    }

    func testHistorySearchFindsTheTurnAndItsNeighbours() {
        let found = HistorySearch.results(for: "blueberry", in: entries(), now: now)
        XCTAssertTrue(found.contains("plant blueberries"), found)
        XCTAssertTrue(found.contains("scarecrow"), "The turn before")
        XCTAssertTrue(found.contains("weather"), "The turn after")
        XCTAssertFalse(found.contains("Paris"))
        XCTAssertTrue(found.contains("2 min ago"))
        XCTAssertEqual(HistorySearch.results(for: "submarines", in: entries(), now: now), "")
        XCTAssertEqual(HistorySearch.results(for: "what did I say", in: entries(), now: now), "", "No topic words")
    }

    func testLookupToolLines() {
        let find = ToolCall.parse(#"{"t":"history","q":"blueberries"}"#)
        XCTAssertEqual(find?.tool, .history)
        XCTAssertEqual(find?.query, "blueberries")
        XCTAssertEqual(find?.lookupLine, #"{"q":"blueberries","t":"history"}"#)
        let read = ToolCall.parse(##"{"t":"read","b":"#2","p":"end","n":5}"##)
        XCTAssertEqual(read?.blob, 2)
        XCTAssertEqual(read?.part, "end")
        XCTAssertEqual(read?.count, 5)
        XCTAssertNotNil(ToolRunner.validate(read!, app: nil))
    }

    func testBlobsAndSlices() {
        var store = BlobStore()
        let text = (1...200).map { "Line \($0) about nothing much." }.joined(separator: "\n")
            + "\nRefunds take 14 days.\n" + (201...300).map { "Line \($0)." }.joined(separator: "\n")
        let number = store.add(text, source: "clipboard")
        XCTAssertEqual(number, 1)
        XCTAssertEqual(store.add(text, source: "clipboard"), 1, "The same text keeps its number")
        let card = BlobStore.card(store.blob(1)!)
        XCTAssertTrue(card.hasPrefix("#1 clipboard, about"), card)
        let refunds = BlobStore.slice(text, query: "refund policy", part: "", count: nil)
        XCTAssertTrue(refunds.contains("Refunds take 14 days."), refunds)
        XCTAssertLessThan(refunds.count, 200)
        XCTAssertEqual(BlobStore.slice(text, query: "", part: "end", count: 1), "Line 300.")
        XCTAssertTrue(BlobStore.slice(text, query: "", part: "start", count: 2).hasPrefix("Line 1 about"))
        XCTAssertTrue(BlobStore.slice(text, query: "zebras", part: "", count: nil).hasPrefix("(No lines"))
    }

    // MARK: "This"

    func testThisIsMentioned() {
        XCTAssertTrue(ThisContext.mentioned(in: "make this nicer"))
        XCTAssertTrue(ThisContext.mentioned(in: "summarise these files"))
        XCTAssertTrue(ThisContext.mentioned(in: "what does that error mean"))
        XCTAssertTrue(ThisContext.mentioned(in: "translate that"))
        XCTAssertFalse(ThisContext.mentioned(in: "I think that we should go"))
        XCTAssertFalse(ThisContext.mentioned(in: "what's the capital of France"))
    }

    func testThisHint() {
        let selection = ThisContext(kind: .selection, app: "Notes", text: "hi ana")
        let hint = selection.hint(card: nil)
        XCTAssertTrue(hint.contains("the selected text in Notes"))
        XCTAssertTrue(hint.contains("\"hi ana\""))
        XCTAssertTrue(hint.contains("\"s\":\"this\""))
        let tab = ThisContext(kind: .tab, app: "Safari", text: "Tea\nhttps://tea.example")
        XCTAssertFalse(tab.hint(card: nil).contains("\"s\":\"this\""))
        XCTAssertTrue(tab.hint(card: "#1 page").contains("text card #1 page"))
        XCTAssertTrue(ThisContext.asksToEdit("make this nicer"))
        XCTAssertFalse(ThisContext.asksToEdit("what does this say"))
    }

    func testTerminalLastLines() {
        let text = (1...50).map { "line \($0)" }.joined(separator: "\n") + "\n\n"
        let last = ThisContext.lastLines(text, count: 3)
        XCTAssertEqual(last, "line 48\nline 49\nline 50")
    }

    func testSayToolReadsACardAloud() {
        let call = ToolCall.parse(#"{"t":"say","b":2}"#)!
        XCTAssertEqual(call.tool, .say)
        XCTAssertEqual(call.blob, 2)
        XCTAssertNotNil(ToolRunner.validate(call, app: nil))
    }

    func testStepsAndClipboardReads() {
        let step = ToolCall.parse(#"{"t":"keys","k":["cmd+a"],"more":true}"#)
        XCTAssertEqual(step?.more, true)
        XCTAssertEqual(ToolCall.parse(#"{"t":"keys","k":["cmd+a"]}"#)?.more, false)
        let clip = ToolCall.parse(#"{"t":"read","s":"clip"}"#)
        XCTAssertEqual(clip?.source, .clip)
        XCTAssertEqual(clip?.lookupLine, #"{"s":"clip","t":"read"}"#)
    }

    func testTextInTheToolLine() {
        let call = ToolCall.parse(#"{"t":"type","s":"none","x":"replace","w":"Hey, could you send it? Thanks."}"#)
        XCTAssertEqual(call?.text, "Hey, could you send it? Thanks.")
        XCTAssertEqual(ToolCall.parse(#"{"t":"copy","s":"none"}"#)?.text, "")
    }
}

// MARK: - Window text

final class WindowTextTests: XCTestCase {
    final class Node {
        let role: String
        let value: String?
        let children: [Node]
        init(_ role: String, _ value: String? = nil, _ children: [Node] = []) {
            self.role = role
            self.value = value
            self.children = children
        }
    }

    private func collect(_ root: Node, limits: WindowText.Limits = WindowText.Limits()) -> String {
        WindowText.collect(root: root, children: { $0.children }, role: { $0.role },
                           value: { node, role in role == "AXStaticText" ? node.value : nil }, limits: limits)
    }

    func testCollectsTextInOrderWithBlocksOnTheirOwnLines() {
        let page = Node("AXWebArea", nil, [
            Node("AXHeading", nil, [Node("AXStaticText", "Beluga whale")]),
            Node("AXGroup", nil, [Node("AXStaticText", "The beluga is an"), Node("AXLink", nil, [Node("AXStaticText", "Arctic")]),
                                  Node("AXStaticText", "toothed whale.")]),
            Node("AXButton", "Edit")
        ])
        XCTAssertEqual(collect(page), "Beluga whale\nThe beluga is an Arctic toothed whale.")
    }

    func testStopsAtTheLimits() {
        let many = Node("AXGroup", nil, (0..<100).map { Node("AXGroup", nil, [Node("AXStaticText", "line \($0)")]) })
        var limits = WindowText.Limits()
        limits.elements = 20
        let text = collect(many, limits: limits)
        XCTAssertTrue(text.hasPrefix("line 0\nline 1"))
        XCTAssertFalse(text.contains("line 50"))
        limits = WindowText.Limits()
        limits.characters = 30
        XCTAssertLessThanOrEqual(collect(many, limits: limits).count, 30)
    }

    func testPageWordsPointAtTheScreen() {
        XCTAssertTrue(ThisContext.mentioned(in: "Summarise the page"))
        XCTAssertTrue(ThisContext.mentioned(in: "What's this article about?"))
        XCTAssertTrue(ThisContext.mentioned(in: "Find the price on the website"))
        XCTAssertFalse(ThisContext.mentioned(in: "What's the capital of Japan?"))
    }

    func testReadThisLookup() {
        let call = ToolCall.parse(#"{"t":"read","s":"this"}"#)
        XCTAssertEqual(call?.tool, .read)
        XCTAssertEqual(call?.source, .this)
        XCTAssertEqual(call?.lookupLine, #"{"s":"this","t":"read"}"#)
    }
}
