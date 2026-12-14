import XCTest
@testable import VoiceAssistantLibrary

final class HistoryTests: XCTestCase {
    func testTurnThenAnswer() {
        let history = HistoryStore(file: nil)
        history.addTurn(heard: "What time is it")
        history.setAnswer("  It's noon.\n")
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(history.entries[0].heard, "What time is it")
        XCTAssertEqual(history.entries[0].answer, "It's noon.")
    }

    func testNewestFirst() {
        let history = HistoryStore(file: nil)
        history.addTurn(heard: "one")
        history.addTurn(heard: "two")
        XCTAssertEqual(history.entries.map(\.heard), ["two", "one"])
    }

    func testErrorJoinsUnansweredTurn() {
        let history = HistoryStore(file: nil)
        history.addTurn(heard: "Hello")
        history.setError("Server down", heard: "Hello")
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(history.entries[0].error, "Server down")
    }

    func testErrorAfterAnswerAddsTurn() {
        let history = HistoryStore(file: nil)
        history.addTurn(heard: "Hello")
        history.setAnswer("Hi.")
        history.setError("Microphone lost", heard: "")
        XCTAssertEqual(history.entries.count, 2)
        XCTAssertEqual(history.entries[0].error, "Microphone lost")
        XCTAssertEqual(history.entries[1].answer, "Hi.")
    }

    func testKeepsOnlyTheLimit() {
        let history = HistoryStore(file: nil)
        for index in 0..<(HistoryStore.limit + 5) {
            history.addTurn(heard: "\(index)")
        }
        XCTAssertEqual(history.entries.count, HistoryStore.limit)
        XCTAssertEqual(history.entries.first?.heard, "\(HistoryStore.limit + 4)")
    }

    func testClear() {
        let history = HistoryStore(file: nil)
        history.addTurn(heard: "Hello")
        history.clear()
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testSavesAndLoads() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let history = HistoryStore(file: file)
        history.addTurn(heard: "Hello")
        history.setAnswer("Hi.")
        let loaded = HistoryStore(file: file)
        XCTAssertEqual(loaded.entries.map(\.id), history.entries.map(\.id))
        XCTAssertEqual(loaded.entries.first?.heard, "Hello")
        XCTAssertEqual(loaded.entries.first?.answer, "Hi.")
    }

    func testAttachmentsOnTheNewestTurn() {
        let store = HistoryStore(file: nil)
        store.addTurn(heard: "summarise this")
        store.attach(kind: .file, title: "report.pdf", path: "/tmp/report.pdf")
        store.attach(kind: .text, title: "clipboard", text: "long text")
        XCTAssertEqual(store.entries[0].attachments?.map(\.title), ["report.pdf", "clipboard"])
        XCTAssertEqual(store.entries[0].attachments?.first?.path, "/tmp/report.pdf")
    }

    func testOldHistoryWithoutAttachmentsStillLoads() throws {
        let json = #"[{"id":"7C9E6679-7425-40DE-944B-E07FC1F90AE7","date":"2026-12-14T01:00:00Z","heard":"hi","answer":"Hello."}]"#
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try json.write(to: file, atomically: true, encoding: .utf8)
        let store = HistoryStore(file: file)
        XCTAssertEqual(store.entries.first?.heard, "hi")
        XCTAssertNil(store.entries.first?.attachments)
    }

    func testLiveLogSteps() {
        let store = HistoryStore(file: nil)
        store.logStep("⏸ Pause", turnOpen: false)
        XCTAssertEqual(store.pendingSteps.count, 1)
        store.addTurn(heard: "hi")
        XCTAssertEqual(store.entries[0].steps?.map(\.text), ["⏸ Pause"])
        XCTAssertTrue(store.pendingSteps.isEmpty)
        store.logStep("🔧 Brain tool: copy s=none", turnOpen: true)
        XCTAssertEqual(store.entries[0].steps?.count, 2)
        store.logStep("⏸ Next turn", turnOpen: false)
        XCTAssertEqual(store.entries[0].steps?.count, 2)
        XCTAssertEqual(store.pendingSteps.count, 1)
    }
}
