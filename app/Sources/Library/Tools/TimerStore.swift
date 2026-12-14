import Foundation

// MARK: - Timer item

/// One timer, alarm or reminder.
public struct TimerItem: Codable, Equatable, Identifiable {
    public let id: UUID
    public var kind: TimerKind
    public var label: String
    public var fireDate: Date
    /// The turns that set it (Dave, 2026-12-14): when it rings, the Brain
    /// gets them and says a line that fits. Optional, so older files load.
    public var context: String?

    public init(id: UUID = UUID(), kind: TimerKind, label: String, fireDate: Date, context: String? = nil) {
        self.id = id
        self.kind = kind
        self.label = label
        self.fireDate = fireDate
        self.context = context
    }

    /// "Doctor's appointment (4 min)".
    public func title(now: Date = Date()) -> String {
        "\(label) (\(TimerCommands.remaining(until: fireDate, now: now)))"
    }
}

// MARK: - Timer store

/// The timers, saved in `Beluga/timers.json` so they survive a restart.
/// Code owns them: models never see the list unless the user asks about it.
/// Use from the main queue.
public final class TimerStore: ObservableObject {
    /// Waiting timers, soonest first.
    @Published public private(set) var items: [TimerItem] = []
    /// Timers that are ringing now.
    @Published public private(set) var ringing: [TimerItem] = []
    /// When a timer was last added, so the notch can show it in full for a moment.
    @Published public private(set) var lastAdded: Date?
    /// A timer started ringing (the app has the Brain say a line).
    public var onRing: ((TimerItem) -> Void)?

    /// A timer that rang while Beluga was quit still rings at launch if it is
    /// this recent; older ones are dropped.
    public static let lateLimit: TimeInterval = 10 * 60

    /// `~/Library/Application Support/Beluga/timers.json`.
    public static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beluga", isDirectory: true)
            .appendingPathComponent("timers.json")
    }

    /// nil keeps the timers in memory only (tests).
    private let file: URL?
    private var ticker: Timer?

    public init(file: URL? = TimerStore.defaultFile, now: Date = Date()) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([TimerItem].self, from: data) {
            items = saved.filter { $0.fireDate > now.addingTimeInterval(-Self.lateLimit) }.sorted { $0.fireDate < $1.fireDate }
        }
        tick(now: now)
    }

    /// Checks the timers every second (the app calls this; tests call `tick`).
    public func start() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// Moves due timers to `ringing`.
    public func tick(now: Date = Date()) {
        let due = items.filter { $0.fireDate <= now }
        guard !due.isEmpty else { return }
        items.removeAll { $0.fireDate <= now }
        ringing.append(contentsOf: due)
        save()
        due.forEach { onRing?($0) }
    }

    @discardableResult
    public func add(_ request: TimerRequest, now: Date = Date()) -> TimerItem {
        let item = TimerItem(kind: request.kind, label: request.label, fireDate: request.fireDate, context: request.context)
        items.append(item)
        items.sort { $0.fireDate < $1.fireDate }
        lastAdded = now
        save()
        return item
    }

    /// Cancels waiting timers whose label has all of `label`'s words; with
    /// no words, the only timer, or every timer with `all`. Returns the
    /// cancelled ones (none if the words fit several and `all` is false).
    @discardableResult
    public func cancel(label: String, all: Bool) -> [TimerItem] {
        let words = spokenWords(label)
        var matches = words.isEmpty ? items : items.filter { item in
            let itemWords = Set(spokenWords(item.label + " " + item.kind.rawValue))
            return words.allSatisfy { itemWords.contains($0) }
        }
        if !all && matches.count > 1 { matches = [] }
        let ids = Set(matches.map(\.id))
        items.removeAll { ids.contains($0.id) }
        save()
        return matches
    }

    /// Removes timers by id (a demo cleans up the timers it set).
    public func remove(ids: Set<UUID>) {
        guard items.contains(where: { ids.contains($0.id) }) else { return }
        items.removeAll { ids.contains($0.id) }
        save()
    }

    /// Stops the ringing timers.
    public func dismissRinging() {
        ringing.removeAll()
    }

    public var isRinging: Bool { !ringing.isEmpty }

    /// A short list for the Brain: "Pasta at 15:04, in 4 min; Alarm at 07:00, in 9 h".
    public func summary(now: Date = Date()) -> String {
        items.map { "\($0.label) at \(TimerCommands.clockText($0.fireDate)), in \(TimerCommands.remaining(until: $0.fireDate, now: now))" }
            .joined(separator: "; ")
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: file, options: .atomic) }
    }
}
