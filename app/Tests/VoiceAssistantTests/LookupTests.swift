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

    func testTerminalLastLines() {
        let text = (1...50).map { "line \($0)" }.joined(separator: "\n") + "\n\n"
        XCTAssertEqual(WindowText.lastLines(text, count: 3), "line 48\nline 49\nline 50")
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
}
