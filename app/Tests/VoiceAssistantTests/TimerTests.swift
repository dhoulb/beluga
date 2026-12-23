import XCTest
@testable import VoiceAssistantLibrary

final class TimerTests: XCTestCase {
    /// A fixed clock: 2026-12-14 13:00 UTC.
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 13))! }

    private func time(_ hour: Int, _ minute: Int = 0, day: Int = 14) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    // MARK: Time parser

    func testDurations() {
        XCTAssertEqual(TimeParser.parse("in 5 minutes", now: now)?.date, now.addingTimeInterval(300))
        XCTAssertEqual(TimeParser.parse("for twenty five minutes", now: now)?.date, now.addingTimeInterval(1500))
        XCTAssertEqual(TimeParser.parse("for an hour and a half", now: now)?.date, now.addingTimeInterval(5400))
        XCTAssertEqual(TimeParser.parse("in half an hour", now: now)?.date, now.addingTimeInterval(1800))
        XCTAssertEqual(TimeParser.parse("for 1 hour 30 minutes", now: now)?.date, now.addingTimeInterval(5400))
        XCTAssertEqual(TimeParser.parse("for 90 seconds", now: now)?.date, now.addingTimeInterval(90))
        XCTAssertEqual(TimeParser.parse("a 5 minute timer", now: now)?.date, now.addingTimeInterval(300))
    }

    func testClockTimes() {
        XCTAssertEqual(TimeParser.parse("at 3", now: now, calendar: calendar)?.date, time(15))
        XCTAssertEqual(TimeParser.parse("at three o'clock", now: now, calendar: calendar)?.date, time(15))
        XCTAssertEqual(TimeParser.parse("at 3:30 pm", now: now, calendar: calendar)?.date, time(15, 30))
        XCTAssertEqual(TimeParser.parse("at 15:45", now: now, calendar: calendar)?.date, time(15, 45))
        XCTAssertEqual(TimeParser.parse("at half past four", now: now, calendar: calendar)?.date, time(16, 30))
        XCTAssertEqual(TimeParser.parse("at quarter to 5", now: now, calendar: calendar)?.date, time(16, 45))
        XCTAssertEqual(TimeParser.parse("at 7 am", now: now, calendar: calendar)?.date, time(7, day: 15))
        XCTAssertEqual(TimeParser.parse("at 9 tomorrow", now: now, calendar: calendar)?.date, time(9, day: 15))
        XCTAssertEqual(TimeParser.parse("at noon", now: now, calendar: calendar)?.date, time(12, day: 15))
        // 1 pm has passed today, so "at 1" is 1 am tomorrow.
        XCTAssertEqual(TimeParser.parse("at 1", now: now.addingTimeInterval(60), calendar: calendar)?.date, time(1, day: 15))
    }

    func testNoTime() {
        XCTAssertNil(TimeParser.parse("when the match starts", now: now, calendar: calendar))
    }

    func testVagueTimes() {
        XCTAssertEqual(TimeParser.parse("after lunch", now: now, calendar: calendar)?.date, time(13, 30))
        XCTAssertEqual(TimeParser.parse("tonight", now: now, calendar: calendar)?.date, time(20))
        XCTAssertEqual(TimeParser.parse("tomorrow morning", now: now, calendar: calendar)?.date, time(9, day: 15))
    }

    // MARK: The Brain's timers

    private func date(_ json: String, _ words: String) -> Date? {
        ToolCall.parse(json).flatMap { TimerCommands.date(for: $0, words: words, now: now, calendar: calendar) }
    }

    func testBrainTimerTimes() {
        XCTAssertEqual(date(#"{"t":"timer","in":"40 min","l":"bread"}"#, "forty minutes for the bread"), now.addingTimeInterval(2400))
        XCTAssertEqual(date(#"{"t":"timer","in":300}"#, "five minutes"), now.addingTimeInterval(300))
        XCTAssertEqual(date(#"{"t":"timer","at":"18:00","l":"call mom"}"#, "Remind me to call mom at six"), time(18))
        XCTAssertEqual(date(#"{"t":"timer","at":"07:30"}"#, "Wake me when it's light"), time(7, 30, day: 15), "The next 7:30 in the morning, never the evening")
        XCTAssertNil(date(#"{"t":"timer","at":"25:00"}"#, "at 25"))
    }

    func testTheUsersDayWins() {
        // 1 pm now: "at three tomorrow afternoon" is not today's 15:00.
        XCTAssertEqual(date(#"{"t":"timer","at":"15:00"}"#, "Remind me at 3 pm tomorrow"), time(15, day: 15))
    }

    func testStoppingAndCancelling() throws {
        let store = TimerStore(file: nil, now: now)
        store.add(TimerRequest(kind: .timer, label: "Eggs", fireDate: now.addingTimeInterval(30)), now: now)
        store.add(TimerRequest(kind: .timer, label: "Pasta", fireDate: now.addingTimeInterval(600)), now: now)
        store.add(TimerRequest(kind: .timer, label: "Tea", fireDate: now.addingTimeInterval(900)), now: now)
        XCTAssertThrowsError(try ConversationEngine.cancelTimer("", in: store)) { error in
            XCTAssertEqual(error as? StepError, .notFound("which timer? There are: Eggs, Pasta, Tea."))
        }
        store.tick(now: now.addingTimeInterval(31))
        XCTAssertEqual(try ConversationEngine.cancelTimer("eggs", in: store), "stopped the ringing timer")
        XCTAssertFalse(store.isRinging)
        XCTAssertEqual(store.items.count, 2, "The others go on")
        XCTAssertEqual(try ConversationEngine.cancelTimer("pasta", in: store), "cancelled Pasta")
        XCTAssertEqual(try ConversationEngine.cancelTimer("all", in: store), "cancelled Tea")
        XCTAssertThrowsError(try ConversationEngine.cancelTimer("tea", in: store))
    }

    func testRemaining() {
        XCTAssertEqual(TimerCommands.remaining(until: now.addingTimeInterval(45), now: now), "45 s")
        XCTAssertEqual(TimerCommands.remaining(until: now.addingTimeInterval(4 * 60 + 10), now: now), "4 min")
        XCTAssertEqual(TimerCommands.remaining(until: now.addingTimeInterval(80 * 60), now: now), "1 h 20 min")
        XCTAssertEqual(TimerItem(kind: .reminder, label: "Doctor's appointment", fireDate: now.addingTimeInterval(240)).title(now: now),
                       "Doctor's appointment (4 min)")
    }

    // MARK: Store

    func testStoreRingsAndCancels() {
        let store = TimerStore(file: nil, now: now)
        store.add(TimerRequest(kind: .timer, label: "Pasta", fireDate: now.addingTimeInterval(60)), now: now)
        store.add(TimerRequest(kind: .timer, label: "Tea", fireDate: now.addingTimeInterval(30)), now: now)
        XCTAssertEqual(store.items.map(\.label), ["Tea", "Pasta"])
        store.tick(now: now.addingTimeInterval(31))
        XCTAssertEqual(store.ringing.map(\.label), ["Tea"])
        store.dismissRinging()
        XCTAssertFalse(store.isRinging)
        XCTAssertEqual(store.cancel(label: "pasta", all: false).map(\.label), ["Pasta"])
        XCTAssertTrue(store.items.isEmpty)
    }

    func testCancelNeedsOneMatchUnlessAll() {
        let store = TimerStore(file: nil, now: now)
        store.add(TimerRequest(kind: .timer, label: "Pasta", fireDate: now.addingTimeInterval(60)), now: now)
        store.add(TimerRequest(kind: .timer, label: "Tea", fireDate: now.addingTimeInterval(30)), now: now)
        XCTAssertTrue(store.cancel(label: "", all: false).isEmpty)
        XCTAssertEqual(store.cancel(label: "", all: true).count, 2)
    }

    func testStoreSavesAndLoads() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("timers-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = TimerStore(file: file, now: now)
        store.add(TimerRequest(kind: .alarm, label: "Alarm", fireDate: now.addingTimeInterval(3600)), now: now)
        let loaded = TimerStore(file: file, now: now)
        XCTAssertEqual(loaded.items.map(\.label), ["Alarm"])
    }

    func testRingingTimerKeepsItsConversation() {
        let store = TimerStore(file: nil)
        var rang: [TimerItem] = []
        store.onRing = { rang.append($0) }
        let now = Date()
        store.add(TimerRequest(kind: .timer, label: "Pasta", fireDate: now.addingTimeInterval(60), context: "User: pasta timer for 10 minutes"))
        store.tick(now: now.addingTimeInterval(61))
        XCTAssertEqual(rang.map(\.label), ["Pasta"])
        XCTAssertEqual(rang.first?.context, "User: pasta timer for 10 minutes")
        let question = ConversationEngine.ringQuestion(rang[0])
        XCTAssertTrue(question.contains("\"Pasta\" just went off"))
        XCTAssertTrue(question.contains("pasta timer for 10 minutes"))
    }

    func testTimerContextKeepsTwoTurnsBefore() {
        let history = ["a", "b", "c"].map { ConversationMemory.Exchange(words: $0, spoken: $0.uppercased(), messages: []) }
        XCTAssertEqual(ConversationEngine.timerContext(question: "timer", history: history),
                       "User: b\nBeluga: B\nUser: c\nBeluga: C\nUser: timer")
    }
}
