import Foundation

// MARK: - History entry

/// One turn: what Beluga heard, and its answer or the error.
public struct HistoryEntry: Codable, Equatable, Identifiable {
    public let id: UUID
    public let date: Date
    public var heard: String
    public var answer: String?
    public var error: String?
    /// Long text and files the turn used ("this", a long clipboard): chips
    /// in the History window. Optional, so older history files still load.
    public var attachments: [HistoryAttachment]?
    /// The live log: each step of the turn (pauses, emoji, decisions, tool
    /// lines, timings). Optional, so older history files still load.
    public var steps: [HistoryStep]?

    public init(id: UUID = UUID(), date: Date = Date(), heard: String, answer: String? = nil, error: String? = nil,
                attachments: [HistoryAttachment]? = nil) {
        self.id = id
        self.date = date
        self.heard = heard
        self.answer = answer
        self.error = error
        self.attachments = attachments
    }
}

/// One step of a turn in the live log.
public struct HistoryStep: Codable, Equatable {
    public var date: Date
    public var text: String

    public init(date: Date = Date(), text: String) {
        self.date = date
        self.text = text
    }
}

/// A file or a long text that a turn used. Text is saved beside
/// history.json (`history-texts/<id>.txt`); files are only linked.
public struct HistoryAttachment: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable { case file, text }
    public var id = UUID()
    public var kind: Kind
    /// "clipboard", "the selected text in Notes", "report.pdf".
    public var title: String
    /// The file, or the saved text.
    public var path: String

    public init(kind: Kind, title: String, path: String) {
        self.kind = kind
        self.title = title
        self.path = path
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
        var entry = HistoryEntry(date: date, heard: heard)
        // Steps from while the user was still talking belong to this turn.
        if !pendingSteps.isEmpty { entry.steps = pendingSteps }
        pendingSteps = []
        entries.insert(entry, at: 0)
        if entries.count > Self.limit {
            for old in entries[Self.limit...] {
                for item in old.attachments ?? [] where item.kind == .text && !item.path.isEmpty {
                    try? FileManager.default.removeItem(atPath: item.path)
                }
            }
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

    /// Steps logged before the turn's words were final.
    @Published public private(set) var pendingSteps: [HistoryStep] = []

    /// Adds a step to the live log: to the current turn once it exists, else
    /// held for the next one. `turnOpen`: the newest turn is still running.
    public func logStep(_ text: String, turnOpen: Bool, date: Date = Date()) {
        let step = HistoryStep(date: date, text: text)
        if turnOpen, !entries.isEmpty {
            entries[0].steps = (entries[0].steps ?? []) + [step]
            save()
        } else {
            pendingSteps.append(step)
            if pendingSteps.count > 200 { pendingSteps.removeFirst(pendingSteps.count - 200) }
        }
    }

    /// Drops steps that belong to no saved turn (a demo, nothing heard).
    public func dropPendingSteps() {
        pendingSteps = []
    }

    /// Adds a file or a long text to the newest turn. Text is saved in a
    /// file beside history.json; in-memory stores keep only the title.
    public func attach(kind: HistoryAttachment.Kind, title: String, text: String? = nil, path: String? = nil) {
        guard !entries.isEmpty else { return }
        var location = path ?? ""
        if kind == .text, let text, let file {
            let folder = file.deletingLastPathComponent().appendingPathComponent("history-texts", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(UUID().uuidString + ".txt")
            if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil { location = url.path }
        }
        var list = entries[0].attachments ?? []
        list.append(HistoryAttachment(kind: kind, title: title, path: location))
        entries[0].attachments = list
        save()
    }

    /// Deletes every turn, and the saved texts.
    public func clear() {
        entries = []
        if let file {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent().appendingPathComponent("history-texts"))
        }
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
