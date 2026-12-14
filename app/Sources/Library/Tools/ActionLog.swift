import Foundation

// MARK: - Action log

/// Everything Beluga did in the last few minutes (copies, typing, apps).
/// Code keeps it and decides what, if anything, the Brain needs to know:
/// "a bit more", "make it shorter" and "change that" act on the last action
/// (Dave, 2026-12-14). Models never see the whole log.
public struct ActionLog {
    public enum Kind: String, Equatable {
        case copied, typed
    }

    public struct Entry: Equatable {
        public var kind: Kind
        public var text: String
        public var date: Date
        /// The app typed into.
        public var appBundle: String?
        /// The clipboard change count after a copy, to tell if it is still ours.
        public var changeCount: Int?
    }

    /// How long actions are kept.
    public static let keep: TimeInterval = 10 * 60

    public private(set) var entries: [Entry] = []

    public init() {}

    public mutating func add(_ entry: Entry) {
        entries.append(entry)
        prune(now: entry.date)
    }

    public mutating func prune(now: Date = Date()) {
        entries.removeAll { now.timeIntervalSince($0.date) > Self.keep }
        if entries.count > 20 { entries.removeFirst(entries.count - 20) }
    }

    public func last(now: Date = Date()) -> Entry? {
        entries.last.flatMap { now.timeIntervalSince($0.date) <= Self.keep ? $0 : nil }
    }

    /// Words that change the last thing done, not a new request.
    static let followUpStarts = ["a bit more", "a little more", "bit more", "more", "add", "also add", "and add",
                                 "change that", "change it", "make it", "make that", "shorter", "longer", "less",
                                 "actually", "no make it", "can you make it", "now make it", "undo that", "put back"]

    /// True if the words follow up on the last action ("a bit more formal",
    /// "add that I'll be late", "make it shorter").
    public static func isFollowUp(_ text: String) -> Bool {
        let words = spokenWords(text).filter { !["beluga", "ok", "okay", "um", "uh", "please", "and", "so"].contains($0) }
        let start = " " + words.joined(separator: " ") + " "
        return followUpStarts.contains { start.hasPrefix(" \($0) ") }
    }

    /// The hint for the Brain about the last action.
    public static func hint(_ entry: Entry, now: Date = Date()) -> String {
        let ago = Int(now.timeIntervalSince(entry.date))
        let when = ago < 60 ? "\(ago) s ago" : "\(ago / 60) min ago"
        let what = entry.kind == .copied ? "copied to the clipboard" : "typed at the cursor"
        // The whole reply: with the tool alone the Brain left out "x" and
        // typed after the old text (demo, 2026-12-14).
        let reply = entry.kind == .copied ? #"{"do":{"t":"copy","s":"none","w":"…"},"say":"Copied."}"#
                                          : #"{"do":{"t":"type","s":"none","x":"again","w":"…"},"say":"✍️"}"#
        return ToolPrompts.hint("Beluga \(what) \(when): \"\(entry.text)\". To change it, \(reply) with the full new text in \"w\".")
    }
}
