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
}
