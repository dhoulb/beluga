import XCTest
@testable import VoiceAssistantLibrary

final class BargeInTests: XCTestCase {
    private func decide(_ heard: String, speaking: String = "The capital of Japan is Tokyo.", seconds: TimeInterval = 0.8) -> BargeIn? {
        BargeIn.decide(heard: heard, speaking: speaking, wakeWord: "Beluga", seconds: seconds)
    }

    func testShortStopWordsCut() {
        XCTAssertEqual(decide("Stop."), .stop)
        XCTAssertEqual(decide("Enough!"), .stop)
        XCTAssertEqual(decide("OK, stop."), .stop)
        XCTAssertEqual(decide("Beluga, stop."), .listen, "The wake word always listens")
        XCTAssertEqual(decide("That's enough."), .stop)
    }

    func testStopInsideASentenceNeverCuts() {
        XCTAssertNil(decide("I need to stop at the shops."))
        XCTAssertNil(decide("Stop.", seconds: 3), "Too long to be a stop on its own")
        XCTAssertNil(decide("yeah"))
        XCTAssertNil(decide(""))
    }

    func testBelugasOwnWordsNeverCut() {
        XCTAssertNil(decide("Stop.", speaking: "Stop the pasta when it boils."))
        XCTAssertNil(decide("Enough.", speaking: "That should be enough for two."))
        XCTAssertNil(decide("Beluga", speaking: "I'm Beluga, a voice assistant."))
        XCTAssertNil(decide("copy this", speaking: "Say copy this, then your note."))
    }

    func testWakeWordAndDictationListen() {
        XCTAssertEqual(decide("Beluga, what time is it?", seconds: 2.5), .listen)
        XCTAssertEqual(decide("Copy this: buy milk", seconds: 3), .listen)
        XCTAssertNil(decide("a beluga whale is white"), "A description, not a call")
    }
}
