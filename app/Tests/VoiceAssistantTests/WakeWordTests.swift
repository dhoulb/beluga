import XCTest
@testable import VoiceAssistantLibrary

final class WakeWordTests: XCTestCase {
    func testMatchesTheWordAtTheStart() {
        for heard in ["Beluga, how far away is the moon?", "Beluga.", "beluga what's the weather",
                      "Hey Baluga, set a timer", "Okay Beluga, copy that", "Be luga, hello"] {
            XCTAssertTrue(WakeWord.matches(heard, wakeWord: "Beluga"), heard)
        }
    }

    /// The near misses from the 2026-12-13 test (77 phrases, none triggered).
    func testIgnoresOtherSpeech() {
        for heard in ["Bella, come here please.", "Below the bridge there's a river", "I'll be looking at the map later",
                      "Ballooning costs are a problem", "Hello.", "I saw a beluga whale at the aquarium", "", "Hey"] {
            XCTAssertFalse(WakeWord.matches(heard, wakeWord: "Beluga"), heard)
        }
    }

    func testCustomWords() {
        XCTAssertTrue(WakeWord.matches("Jarvis, lights on", wakeWord: "Jarvis"))
        XCTAssertTrue(WakeWord.matches("Hey computer, what time is it", wakeWord: "Hey Computer"))
        XCTAssertFalse(WakeWord.matches("Computer, what time is it", wakeWord: "Hey Computer"))
        XCTAssertTrue(WakeWord.matches("Bob, hi", wakeWord: "bob"))
        XCTAssertFalse(WakeWord.matches("Rob, hi", wakeWord: "Bob"), "Short words must match exactly")
    }

    func testTolerance() {
        XCTAssertEqual(WakeWord.tolerance(letters: 3), 0)
        XCTAssertEqual(WakeWord.tolerance(letters: 6), 1)
        XCTAssertEqual(WakeWord.tolerance(letters: 10), 2)
    }

    func testModelPrefersTheListeningChoiceThenParakeet() {
        let all: Set<String> = ["parakeet", "whisper-small-en"]
        XCTAssertEqual(WakeWord.model(selectedID: "whisper-small-en", installedIDs: all, whisperCppInstalled: true)?.id, "whisper-small-en")
        XCTAssertEqual(WakeWord.model(selectedID: ModelCatalog.macID, installedIDs: all, whisperCppInstalled: true)?.id, "parakeet")
        XCTAssertEqual(WakeWord.model(selectedID: nil, installedIDs: ["whisper-small-en"], whisperCppInstalled: true)?.id, "whisper-small-en")
        XCTAssertNil(WakeWord.model(selectedID: nil, installedIDs: [], whisperCppInstalled: true))
        XCTAssertNil(WakeWord.model(selectedID: "parakeet", installedIDs: all, whisperCppInstalled: false))
    }

    /// 2026-12-13: "Beluga, how far away is the moon?" never ended, because
    /// the turn rules saw "beluga" as the first word.
    func testTurnRulesSkipTheName() {
        XCTAssertEqual(EmotionModel.decideTurn(transcript: "Beluga, how far away is the moon?", model: .continue), .respond)
        XCTAssertEqual(EmotionModel.decideTurn(transcript: "Hey Jarvis, what time is it", model: .continue, names: ["beluga", "Jarvis"]), .respond)
        XCTAssertEqual(EmotionModel.decideTurn(transcript: "Beluga", model: .continue), .continue)
    }

    func testWakeWordAnywhere() {
        XCTAssertTrue(WakeWord.matchesAnywhere("OK so, Beluga, what's the time?", wakeWord: "Beluga"))
        XCTAssertTrue(WakeWord.matchesAnywhere("I was thinking Baluga set a timer", wakeWord: "Beluga"))
        XCTAssertTrue(WakeWord.matchesAnywhere("Beluga", wakeWord: "Beluga"))
        XCTAssertFalse(WakeWord.matchesAnywhere("I saw a beluga whale today", wakeWord: "Beluga"))
        XCTAssertFalse(WakeWord.matchesAnywhere("the beluga was huge", wakeWord: "Beluga"))
        XCTAssertFalse(WakeWord.matchesAnywhere("belugas are white", wakeWord: "Beluga"))
        XCTAssertFalse(WakeWord.matchesAnywhere("what's the time", wakeWord: "Beluga"))
    }
}
