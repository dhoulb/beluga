import Foundation

// MARK: - Timer kinds

/// What the user asked for. All three ring the same way; the kind only
/// changes the default label and the note for the Brain.
public enum TimerKind: String, Codable, Equatable {
    case timer, alarm, reminder

    /// The label when the user gave none.
    var defaultLabel: String {
        switch self {
        case .timer: return "Timer"
        case .alarm: return "Alarm"
        case .reminder: return "Reminder"
        }
    }
}

/// A timer to set: what it is called and when it rings.
public struct TimerRequest: Equatable {
    public var kind: TimerKind
    public var label: String
    public var fireDate: Date
    /// The conversation that set it, for the Brain's line when it rings.
    public var context: String?
    /// Said as a clock time ("at 6 pm"), not a duration ("in 5 minutes").
    public var isClock = false

    public init(kind: TimerKind, label: String, fireDate: Date, context: String? = nil, isClock: Bool = false) {
        self.isClock = isClock
        self.kind = kind
        self.label = label
        self.fireDate = fireDate
        self.context = context
    }
}

/// A timer command that code understood with no model.
public enum TimerCommand: Equatable {
    case set(TimerRequest)
    /// Cancel timers whose label has these words (empty: the only one, or all
    /// with `all`).
    case cancel(label: String, all: Bool)
    /// "How long is left on my timer?"
    case list
}

// MARK: - Time parser

/// Finds a time in spoken words: "in 5 minutes", "for an hour and a half",
/// "at 3", "at half past four", "3 o'clock", "at 7:30 pm tomorrow". Pure, so
/// it is tested with a fixed clock.
public enum TimeParser {
    public struct Match: Equatable {
        public let date: Date
        /// True for "in 5 minutes", false for "at 3".
        public let isDuration: Bool
        /// The words that said the time, to remove them from the label.
        public let phrase: String
    }

    /// Spoken numbers to digits: "twenty five" → "25", "a half" stays.
    static func digits(_ text: String) -> String {
        let units = ["zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                     "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
                     "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19]
        let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90]
        var words = text.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").map(String.init)
        var result: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index].lowercased().trimmingCharacters(in: .punctuationCharacters)
            let tail = String(words[index].reversed().prefix { $0.isPunctuation && $0 != "'" }.reversed())
            if let ten = tens[word] {
                let next = index + 1 < words.count ? words[index + 1].lowercased().trimmingCharacters(in: .punctuationCharacters) : ""
                if let unit = units[next], unit > 0, unit < 10 {
                    result.append("\(ten + unit)")
                    index += 2
                    continue
                }
                result.append("\(ten)" + tail)
            } else if let unit = units[word] {
                result.append("\(unit)" + tail)
            } else {
                result.append(words[index])
            }
            index += 1
        }
        words = result
        return words.joined(separator: " ")
    }

    static let durationPattern = #"(?:\b(?:in|for|after)\s+)?\b(an?|\d+(?:\.\d+)?|half an?)\s*(hours?|hrs?|minutes?|mins?|seconds?|secs?)\b(?:\s+and\s+(a half)|\s+(?:and\s+)?(\d+)\s*(minutes?|mins?|seconds?|secs?)\b)?"#
    static let clockPattern = #"(?:\b(?:at|for|by)\s+)?\b(?:(half past|quarter past|quarter to)\s+(\d{1,2})|(\d{1,2})(?:[:.](\d{2}))?\s*(a\.?m\.?|p\.?m\.?|o'?clock)|(?:at|for|by)\s+(\d{1,2})(?:[:.](\d{2}))?|(noon|midday|midnight))\b"#

    /// Vague times and the clock time they mean.
    static let vagueTimes: [(phrase: String, hour: Int, minute: Int)] = [
        ("after lunch", 13, 30), ("at lunchtime", 12, 30), ("at lunch", 12, 30), ("lunchtime", 12, 30),
        ("this afternoon", 15, 0), ("in the afternoon", 15, 0), ("this evening", 19, 0), ("in the evening", 19, 0),
        ("tonight", 20, 0), ("after dinner", 20, 0), ("before bed", 22, 0), ("tomorrow morning", 9, 0),
        ("in the morning", 9, 0), ("this morning", 9, 0), ("end of the day", 17, 30), ("after work", 18, 0)
    ]

    /// The first time in `text`, or nil.
    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Match? {
        let text = digits(text)
        if let match = duration(in: text, now: now) { return match }
        if let match = clock(in: text, now: now, calendar: calendar) { return match }
        return vague(in: text, now: now, calendar: calendar)
    }

    /// "After lunch" is 1:30 pm, "tonight" 8 pm: the next such time.
    static func vague(in text: String, now: Date, calendar: Calendar) -> Match? {
        let lower = " " + spokenWords(text).joined(separator: " ") + " "
        for (phrase, hour, minute) in vagueTimes where lower.contains(" \(phrase) ") {
            let tomorrow = phrase.hasPrefix("tomorrow") || lower.contains(" tomorrow ")
            guard let date = nextDate(hour: hour, minute: minute, half: "fixed", dayOffset: tomorrow ? 1 : 0,
                                      now: now, calendar: calendar) else { continue }
            return Match(date: date, isDuration: false, phrase: phrase)
        }
        return nil
    }

    static func duration(in text: String, now: Date) -> Match? {
        guard let regex = try? NSRegularExpression(pattern: durationPattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]).lowercased() }
        }
        guard let amountText = group(1), let unitText = group(2) else { return nil }
        let amount: Double
        switch amountText {
        case "a", "an": amount = 1
        case "half a", "half an": amount = 0.5
        default: amount = Double(amountText) ?? 0
        }
        var seconds = amount * unitSeconds(unitText)
        if group(3) != nil { seconds += 0.5 * unitSeconds(unitText) }
        if let extra = group(4).flatMap(Double.init), let extraUnit = group(5) { seconds += extra * unitSeconds(extraUnit) }
        guard seconds >= 1, let range = Range(match.range, in: text) else { return nil }
        return Match(date: now.addingTimeInterval(seconds), isDuration: true, phrase: String(text[range]))
    }

    static func unitSeconds(_ unit: String) -> Double {
        if unit.hasPrefix("h") { return 3600 }
        if unit.hasPrefix("m") { return 60 }
        return 1
    }

    static func clock(in text: String, now: Date, calendar: Calendar) -> Match? {
        guard let regex = try? NSRegularExpression(pattern: clockPattern, options: .caseInsensitive) else { return nil }
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            func group(_ index: Int) -> String? {
                Range(match.range(at: index), in: text).map { String(text[$0]).lowercased() }
            }
            var hour: Int
            var minute = 0
            var half: String?  // "am" or "pm"
            if let words = group(1), let base = group(2).flatMap(Int.init) {
                hour = base
                switch words {
                case "half past": minute = 30
                case "quarter past": minute = 15
                default: hour = base - 1; minute = 45
                }
            } else if let base = group(3).flatMap(Int.init) {
                hour = base
                minute = group(4).flatMap(Int.init) ?? 0
                let suffix = group(5) ?? ""
                if suffix.hasPrefix("a") { half = "am" } else if suffix.hasPrefix("p") { half = "pm" }
            } else if let base = group(6).flatMap(Int.init) {
                hour = base
                minute = group(7).flatMap(Int.init) ?? 0
            } else if let word = group(8) {
                hour = word == "midnight" ? 0 : 12
                half = "fixed"
            } else {
                continue
            }
            guard hour >= 0, hour <= 23, minute >= 0, minute < 60, let range = Range(match.range, in: text) else { continue }
            var phrase = String(text[range])
            let rest = text[range.upperBound...].lowercased()
            let before = text[..<range.lowerBound].lowercased()
            var dayOffset = 0
            if rest.hasPrefix(" tomorrow") || before.hasSuffix("tomorrow ") || before.contains("tomorrow") {
                dayOffset = 1
                if rest.hasPrefix(" tomorrow") { phrase += " tomorrow" }
            }
            if half == nil, rest.hasPrefix(" tonight") || before.contains("tonight") || rest.hasPrefix(" in the evening")
                || rest.hasPrefix(" in the afternoon") {
                half = "pm"
            } else if half == nil, rest.hasPrefix(" in the morning") {
                half = "am"
            }
            let date = nextDate(hour: hour, minute: minute, half: half, dayOffset: dayOffset, now: now, calendar: calendar)
            guard let date else { continue }
            return Match(date: date, isDuration: false, phrase: phrase)
        }
        return nil
    }

    /// The next time the clock shows this time. Without am or pm, the sooner
    /// of the two ("at 3" at 1 pm means 3 pm).
    static func nextDate(hour: Int, minute: Int, half: String?, dayOffset: Int, now: Date, calendar: Calendar) -> Date? {
        var hours: [Int]
        switch half {
        case "am": hours = [hour % 12]
        case "pm": hours = [hour % 12 + 12]
        case "fixed": hours = [hour]
        default: hours = hour >= 13 || hour == 0 ? [hour] : [hour % 12, hour % 12 + 12]
        }
        let start = calendar.startOfDay(for: now)
        var candidates: [Date] = []
        for day in dayOffset...(dayOffset + 1) {
            for h in hours {
                if let date = calendar.date(byAdding: DateComponents(day: day, hour: h, minute: minute), to: start), date > now {
                    candidates.append(date)
                }
            }
        }
        return candidates.min()
    }
}

// MARK: - Timer commands

/// Understands timer, alarm and reminder requests with plain rules, so they
/// need no model and no tool text.
public enum TimerCommands {
    static let kindWords: Set<String> = ["timer", "timers", "alarm", "alarms", "remind", "reminder", "reminders"]
    static let cancelWords: Set<String> = ["cancel", "delete", "remove", "clear", "stop", "dismiss"]
    static let listPhrases = ["how long", "how much time", "what timers", "which timers", "what alarms", "what reminders",
                              "time left", "is left", "do i have", "when is", "when's"]

    /// Words removed from the ends of a label.
    static let leadingFiller: Set<String> = [
        "hey", "hi", "ok", "okay", "so", "beluga", "can", "could", "would", "will", "you", "please", "just", "set",
        "start", "make", "create", "add", "put", "me", "a", "an", "the", "my", "new", "timer", "alarm", "reminder",
        "remind", "wake", "up", "for", "to", "about", "that", "of", "called", "named", "saying", "i", "need", "want",
        "also", "and", "quick", "on", "it's", "its"
    ]
    static let trailingFiller: Set<String> = [
        "to", "for", "about", "at", "in", "on", "please", "thanks", "thank", "you", "o'clock", "from", "now", "timer",
        "alarm", "reminder", "today", "tomorrow", "tonight", "and", "a", "the", "me", "set", "up"
    ]

    /// Words that stop a ringing timer when they are the whole turn
    /// ("stop", "OK thanks", "turn it off").
    static let dismissWords: Set<String> = [
        "stop", "ok", "okay", "dismiss", "thanks", "thank", "you", "the", "alarm", "timer", "reminder", "it", "that",
        "off", "turn", "cancel", "shut", "up", "quiet", "enough", "got", "i", "hey", "please", "alright", "right"
    ]

    /// True if the whole turn just asks a ringing timer to stop.
    public static func isDismiss(_ text: String, names: [String] = ["beluga"]) -> Bool {
        let nameWords = Set(names.flatMap { spokenWords($0) })
        let words = spokenWords(text).filter { !nameWords.contains($0) }
        return !words.isEmpty && words.count <= 6 && words.allSatisfy(dismissWords.contains)
    }

    /// True if the words are about timers at all ("timer", "alarm",
    /// "remind me", "wake me up").
    public static func mentionsTimer(_ text: String) -> Bool {
        let words = spokenWords(text)
        return !kindWords.isDisjoint(with: words) || text.lowercased().contains("wake me")
    }

    /// The command, or nil if the words are not a timer command code can
    /// run (the Brain then gets the tool hint).
    /// Reminder, alarm or timer, from the user's words.
    public static func kind(of text: String) -> TimerKind {
        let words = spokenWords(text)
        let lower = " " + words.joined(separator: " ") + " "
        if words.contains(where: { $0.hasPrefix("remind") }) { return .reminder }
        if words.contains(where: { $0.hasPrefix("alarm") }) || lower.contains(" wake me ") { return .alarm }
        return .timer
    }

    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> TimerCommand? {
        guard mentionsTimer(text) else { return nil }
        let words = spokenWords(text)
        let lower = " " + words.joined(separator: " ") + " "
        let kind = kind(of: text)

        if !cancelWords.isDisjoint(with: words), TimeParser.parse(text, now: now, calendar: calendar) == nil {
            let all = words.contains("all") || words.contains("every") || words.contains("everything")
            let label = labelWords(from: words.filter { !cancelWords.contains($0) && !["all", "every", "everything", "timers", "alarms", "reminders"].contains($0) })
            return .cancel(label: label, all: all)
        }
        if listPhrases.contains(where: { lower.contains(" \($0) ") }) {
            return .list
        }
        guard let time = TimeParser.parse(text, now: now, calendar: calendar) else { return nil }
        // Remove the time words, then the command words around the label.
        let timeWords = spokenWords(time.phrase)
        // Keep the user's capitals for the label ("Call Sam").
        var rest = TimeParser.digits(text).replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        if let index = CommandMatcher.find(timeWords, in: rest.map { $0.lowercased() }) {
            rest.removeSubrange(index..<(index + timeWords.count))
        }
        let label = labelWords(from: rest)
        return .set(TimerRequest(kind: kind, label: label.isEmpty ? kind.defaultLabel : label, fireDate: time.date,
                                 isClock: !time.isDuration))
    }

    /// A tidy label from what is left: "my doctor's appointment" → "Doctor's appointment".
    static func labelWords(from words: [String]) -> String {
        var rest = words
        while let first = rest.first, leadingFiller.contains(first.lowercased()) { rest.removeFirst() }
        while let last = rest.last, trailingFiller.contains(last.lowercased()) { rest.removeLast() }
        guard !rest.isEmpty else { return "" }
        let text = rest.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// How long until `date`, short: "45 s", "4 min", "1 h 20 min".
    /// Whole minutes round down, like a clock (4 min 10 s is "4 min").
    public static func remaining(until date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now).rounded(.up)))
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// "15:04" or "3:04 PM", as the Mac shows times.
    public static func clockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
