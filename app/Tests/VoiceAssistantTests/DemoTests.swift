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
        // "At six pm" after "When?" is not a timer with no label: the Brain
        // gets only the time, and knows what it answers.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        guard case .answerTime(let date) = TurnPlan.decide(final: "At six pm.", dictation: nil, lastAnswer: nil,
                                                           answering: true, now: now) else {
            return XCTFail("A time in an answer goes to the Brain with the time")
        }
        XCTAssertEqual(Calendar.current.component(.hour, from: date), 18)
        XCTAssertEqual(TurnPlan.decide(final: "Mum.", dictation: nil, lastAnswer: nil, answering: true), .answer(hint: false))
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

    func testTimerKindFromWords() {
        XCTAssertEqual(TimerCommands.kind(of: "remind me to call Sam"), .reminder)
        XCTAssertEqual(TimerCommands.kind(of: "wake me at 7"), .alarm)
        XCTAssertEqual(TimerCommands.kind(of: "five minutes for the eggs"), .timer)
    }

    func testBrainCanCancelATimer() {
        let call = ToolCall.parse(#"{"t":"timer","x":"cancel","l":"Tea"}"#)
        XCTAssertEqual(call?.change, "cancel")
        XCTAssertEqual(call?.label, "Tea")
        XCTAssertNotNil(ToolRunner.validate(call!, app: nil))
    }

    func testSendNoteIsATypeTool() {
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .type, source: .none), app: nil))
    }

}
