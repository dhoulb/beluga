import Foundation

// MARK: - History entry

/// One turn: what Beluga heard, and its answer or the error.
public struct HistoryEntry: Codable, Equatable, Identifiable {
    public let id: UUID
    public let date: Date
    public var heard: String
    public var answer: String?
    public var error: String?

    public init(id: UUID = UUID(), date: Date = Date(), heard: String, answer: String? = nil, error: String? = nil) {
        self.id = id
        self.date = date
        self.heard = heard
        self.answer = answer
        self.error = error
    }
}

// MARK: - History store

/// The last turns, newest first, kept in a local JSON file so nothing said
/// is lost. Never leaves the Mac. Use from the main queue.
public final class HistoryStore: ObservableObject {
    /// The most turns kept. Older turns are dropped.
    public static let limit = 500

    /// `~/Library/Application Support/Beluga/history.json`.
    public static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beluga", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    /// Newest first.
    @Published public private(set) var entries: [HistoryEntry] = []

    /// nil keeps the history in memory only (tests).
    private let file: URL?

    public init(file: URL? = HistoryStore.defaultFile) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let saved = try? Self.decoder.decode([HistoryEntry].self, from: data) {
            entries = Array(saved.prefix(Self.limit))
        }
    }

    /// Beluga's newest answer, without the note on what a tool did
    /// ("… (copied 42 words to the clipboard)"), for "copy your last answer".
    public var lastSpokenAnswer: String? {
        guard let answer = entries.first(where: { !($0.answer ?? "").isEmpty })?.answer else { return nil }
        return Self.withoutToolNote(answer)
    }

    /// Removes a trailing "(…)" tool note.
    public static func withoutToolNote(_ answer: String) -> String {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(")"), let open = text.range(of: " (", options: .backwards) ?? (text.hasPrefix("(") ? text.startIndex..<text.index(after: text.startIndex) : nil) {
            text = String(text[..<open.lowerBound])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Saves what Beluga heard as a new turn. Returns its id.
    @discardableResult
    public func addTurn(heard: String, date: Date = Date()) -> UUID {
        let entry = HistoryEntry(date: date, heard: heard)
        entries.insert(entry, at: 0)
        if entries.count > Self.limit {
            entries.removeLast(entries.count - Self.limit)
        }
        save()
        return entry.id
    }

    /// Adds the answer to the newest turn.
    public func setAnswer(_ answer: String) {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entries.isEmpty, !text.isEmpty else { return }
        entries[0].answer = text
        save()
    }

    /// Adds the error to the newest turn if it has no answer and heard the
    /// same words; else saves a new turn with the error.
    public func setError(_ message: String, heard: String) {
        if let first = entries.first, first.answer == nil, first.error == nil, first.heard == heard {
            entries[0].error = message
        } else {
            addTurn(heard: heard)
            entries[0].error = message
        }
        save()
    }

    /// Deletes every turn.
    public func clear() {
        entries = []
        save()
    }

    // MARK: - File

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func save() {
        guard let file else { return }
        guard let data = try? Self.encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
