import XCTest
@testable import VoiceAssistantLibrary

final class DemoTests: XCTestCase {
    func testDemoItemsAreComplete() {
        let items = DemoScript.items
        XCTAssertGreaterThan(items.count, 5)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count, "Ids are unique")
        for item in items {
            XCTAssertFalse(item.title.isEmpty)
            XCTAssertFalse(item.announce.isEmpty)
            XCTAssertFalse(item.lines.isEmpty, item.id)
        }
    }

    func testDemoLinesRunTheRightPlans() {
        XCTAssertEqual(TurnPlan.decide(final: "Beluga, off.", dictation: nil, lastAnswer: nil), .stop)
        if case .timer = TurnPlan.decide(final: "Set a timer for one minute for the tea.", dictation: nil, lastAnswer: nil) {} else {
            XCTFail("The timer demo is run by code")
        }
        if case .note = TurnPlan.decide(final: "Copy this: buy milk, eggs and bread.", dictation: nil, lastAnswer: nil) {} else {
            XCTFail("The copy demo is a note")
        }
    }

    func testAnAnswerToBelugasQuestionGoesToTheBrain() {
        // "At six pm" after "What time?" is not a timer with no label.
        if case .timer = TurnPlan.decide(final: "At six pm.", dictation: nil, lastAnswer: nil) {} else {
            XCTFail("On its own, code reads it as a time")
        }
        XCTAssertEqual(TurnPlan.decide(final: "At six pm.", dictation: nil, lastAnswer: nil, answering: true), .answer(hint: false))
    }

    func testDemoVoiceIsTheOtherGender() {
        XCTAssertEqual(DemoPlayer.otherKokoroVoice("af_heart"), "am_michael")
        XCTAssertEqual(DemoPlayer.otherKokoroVoice("bf_emma"), "am_michael")
        XCTAssertEqual(DemoPlayer.otherKokoroVoice("am_michael"), "af_heart")
        XCTAssertEqual(DemoPlayer.otherKokoroVoice(nil), "am_michael", "The default, Heart, is female")
    }

    func testTimerStoreRemovesByID() {
        let store = TimerStore(file: nil)
        let item = store.add(TimerRequest(kind: .timer, label: "Tea", fireDate: Date().addingTimeInterval(60)))
        store.add(TimerRequest(kind: .timer, label: "Oven", fireDate: Date().addingTimeInterval(120)))
        store.remove(ids: [item.id])
        XCTAssertEqual(store.items.map(\.label), ["Oven"])
    }

    func testHearingFixesAreSmall() {
        XCTAssertEqual(ConversationEngine.acceptFix(original: "by milk, eggs and bread", fixed: "buy milk, eggs and bread"), "buy milk, eggs and bread")
        XCTAssertNil(ConversationEngine.acceptFix(original: "by milk, eggs and bread", fixed: "by milk, eggs and bread"))
        XCTAssertNil(ConversationEngine.acceptFix(original: "by milk, eggs and bread", fixed: "Here is your list: milk, eggs, bread and butter for the week"))
        XCTAssertNil(ConversationEngine.acceptFix(original: "by milk", fixed: nil))
    }
}
