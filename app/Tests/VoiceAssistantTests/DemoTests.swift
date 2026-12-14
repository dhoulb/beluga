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

    func testBrainHintsAskForTheToolLine() {
        let note = ToolPrompts.noteHint("by milk", type: false, send: false, cleanUp: false)
        XCTAssertTrue(note.contains("\"t\":\"copy\""))
        XCTAssertTrue(note.contains("by milk"))
        XCTAssertTrue(ToolPrompts.noteHint("hi", type: true, send: true, cleanUp: false).contains("\"t\":\"type\""))
        XCTAssertTrue(ToolPrompts.copyBackHint("", last: true).contains("\"s\":\"last\""))
        XCTAssertTrue(ToolPrompts.keysHint(["return"]).contains("[\"return\"]"))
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
        XCTAssertNotNil(ToolRunner.validate(call!, transcript: "cancel the tea timer", app: nil))
    }

    func testSendNoteIsATypeTool() {
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .type, source: .none), transcript: "send this to Ana hello", app: nil))
    }

    func testEchoAfterAnswerIsIgnored() {
        XCTAssertTrue(ConversationEngine.isLikelyEcho("Yeah.", speechAfterAnswer: 0.4, answeringQuestion: false))
        XCTAssertFalse(ConversationEngine.isLikelyEcho("Yeah.", speechAfterAnswer: 0.4, answeringQuestion: true))
        XCTAssertFalse(ConversationEngine.isLikelyEcho("Yeah.", speechAfterAnswer: 3, answeringQuestion: false))
        XCTAssertFalse(ConversationEngine.isLikelyEcho("Yeah, what about Germany?", speechAfterAnswer: 0.4, answeringQuestion: false))
        XCTAssertFalse(ConversationEngine.isLikelyEcho("Yeah.", speechAfterAnswer: nil, answeringQuestion: false))
    }
}
