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

    private func parse(_ text: String) -> TimerCommand? {
        TimerCommands.parse(text, now: now, calendar: calendar)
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

    // MARK: Commands

    func testSetTimerWithLabel() {
        XCTAssertEqual(parse("Set a timer for 5 minutes for the pasta"),
                       .set(TimerRequest(kind: .timer, label: "Pasta", fireDate: now.addingTimeInterval(300))))
        XCTAssertEqual(parse("Set a timer for 10 minutes"),
                       .set(TimerRequest(kind: .timer, label: "Timer", fireDate: now.addingTimeInterval(600))))
    }

    func testReminders() {
        XCTAssertEqual(parse("Remind me at 3 o'clock about my doctor's appointment"),
                       .set(TimerRequest(kind: .reminder, label: "Doctor's appointment", fireDate: time(15), isClock: true)))
        XCTAssertEqual(parse("Beluga, remind me to call mum in 10 minutes"),
                       .set(TimerRequest(kind: .reminder, label: "Call mum", fireDate: now.addingTimeInterval(600))))
    }

    func testAlarms() {
        XCTAssertEqual(parse("Wake me up at 7 am"),
                       .set(TimerRequest(kind: .alarm, label: "Alarm", fireDate: time(7, day: 15), isClock: true)))
        XCTAssertEqual(parse("Set an alarm for 6:30"),
                       .set(TimerRequest(kind: .alarm, label: "Alarm", fireDate: time(18, 30), isClock: true)))
    }

    func testCancelAndList() {
        XCTAssertEqual(parse("Cancel the pasta timer"), .cancel(label: "Pasta", all: false))
        XCTAssertEqual(parse("Cancel all my timers"), .cancel(label: "", all: true))
        XCTAssertEqual(parse("How long is left on my timer?"), .list)
    }

    func testVagueTimes() {
        XCTAssertEqual(parse("Remind me after lunch to call Sam"),
                       .set(TimerRequest(kind: .reminder, label: "Call Sam", fireDate: time(13, 30), isClock: true)))
        XCTAssertEqual(TimeParser.parse("tonight", now: now, calendar: calendar)?.date, time(20))
        XCTAssertEqual(TimeParser.parse("tomorrow morning", now: now, calendar: calendar)?.date, time(9, day: 15))
    }

    func testUnreadableTimeGoesToTheBrain() {
        XCTAssertNil(parse("Remind me when the match starts to call Sam"))
        XCTAssertEqual(TurnPlan.decide(final: "Remind me when the match starts to call Sam", dictation: nil, lastAnswer: nil, now: now),
                       .answer(hint: true))
        XCTAssertNil(parse("What time is it?"))
    }

    func testTurnPlans() {
        XCTAssertEqual(TurnPlan.decide(final: "Set a timer for 5 minutes", dictation: nil, lastAnswer: nil, now: now),
                       .timer(.set(TimerRequest(kind: .timer, label: "Timer", fireDate: now.addingTimeInterval(300)))))
        XCTAssertEqual(TurnPlan.decide(final: "OK stop", dictation: nil, lastAnswer: nil, ringing: true, now: now), .dismissTimers)
        XCTAssertEqual(TurnPlan.decide(final: "Beluga, turn it off", dictation: nil, lastAnswer: nil, ringing: true, now: now), .dismissTimers)
        XCTAssertNotEqual(TurnPlan.decide(final: "OK stop", dictation: nil, lastAnswer: nil, ringing: false, now: now), .dismissTimers)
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

    func testClockTimeInInMeansAt() {
        XCTAssertEqual(ToolCall.parse(#"{"t":"timer","in":"13:00","l":"Call Sam"}"#)?.at, "13:00")
        XCTAssertNil(ToolCall.parse(#"{"t":"timer","in":"13:00","l":"Call Sam"}"#)?.seconds)
    }

    func testBrainTimerTool() {
        XCTAssertEqual(ToolCall.parse(#"{"t":"timer","in":300,"l":"Tea"}"#), ToolCall(tool: .timer, seconds: 300, label: "Tea"))
        // Only keys are checked against the words now (284bd01).
        XCTAssertNotNil(ToolRunner.validate(ToolCall(tool: .timer, seconds: 300), app: nil))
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
        let history = [ConversationMemory.Exchange(user: "a", assistant: "A"), ConversationMemory.Exchange(user: "b", assistant: "B"),
                       ConversationMemory.Exchange(user: "c", assistant: "C")]
        XCTAssertEqual(ConversationEngine.timerContext(question: "timer", history: history),
                       "User: b\nBeluga: B\nUser: c\nBeluga: C\nUser: timer")
    }
}

final class ClockToolHintTests: XCTestCase {
    func testClockToolForTheNextTimeOnly() {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 5, minute: 30))!
        let six = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 18, minute: 0))!
        XCTAssertEqual(ToolPrompts.clockTool(six, label: "call mom", now: now), #"{"t":"timer","at":"18:00","l":"call mom"}"#)
        XCTAssertEqual(ToolPrompts.clockTool(six, label: nil, now: now), #"{"t":"timer","at":"18:00"}"#)
        // 7 am tomorrow is not the next 7:00 (today): no "at" line.
        let sevenTomorrow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 7, minute: 0))!
        XCTAssertNil(ToolPrompts.clockTool(sevenTomorrow, label: "Gym", now: now))
    }

    func testParsedClockTimesAreMarked() {
        guard case .set(let clock) = TimerCommands.parse("Remind me to call mom at six pm") else { return XCTFail() }
        XCTAssertTrue(clock.isClock)
        guard case .set(let duration) = TimerCommands.parse("Set a timer for five minutes") else { return XCTFail() }
        XCTAssertFalse(duration.isClock)
    }
}
