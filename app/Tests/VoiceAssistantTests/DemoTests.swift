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
}
