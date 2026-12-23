import Foundation

// MARK: - History search

/// Finds past turns about some words ("what was I saying about
/// blueberries?"). Pure and fast: word overlap, newest first on ties, with
/// one turn either side of each hit, so the Brain gets a few hundred tokens
/// at most.
public enum HistorySearch {
    /// Words that say nothing about a topic.
    static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "at", "for", "with", "about", "is", "are", "was", "were",
        "i", "you", "me", "my", "we", "it", "that", "this", "what", "did", "do", "say", "said", "saying", "talk",
        "talking", "just", "beluga", "earlier", "before", "again", "remind",
    ]

    /// The search words in a query.
    static func keywords(_ query: String) -> [String] {
        spokenWords(query).filter { !stopWords.contains($0) && $0.count > 1 }
    }

    /// Up to `limit` hits (newest-first `entries`), each with its
    /// neighbours, as plain lines. Empty when nothing matches.
    public static func results(for query: String, in entries: [HistoryEntry], now: Date = Date(), limit: Int = 3) -> String {
        let keys = keywords(query)
        guard !keys.isEmpty else { return "" }
        var scored: [(index: Int, score: Int)] = []
        for (index, entry) in entries.enumerated() {
            let words = Set(spokenWords(entry.heard + " " + (entry.answer ?? "")).map(stem))
            // Plurals and short forms: "blueberry" finds "blueberries".
            let score = keys.map(stem).filter { key in words.contains { $0.hasPrefix(key) || key.hasPrefix($0) && $0.count > 3 } }.count
            if score > 0 { scored.append((index, score)) }
        }
        let best = scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }.prefix(limit)
        var shown = Set<Int>()
        var lines: [String] = []
        for hit in best.sorted(by: { $0.index > $1.index }) {
            // Oldest first within a hit: the turn before, the hit, the turn after.
            for index in [hit.index + 1, hit.index, hit.index - 1] where entries.indices.contains(index) && !shown.contains(index) {
                shown.insert(index)
                let entry = entries[index]
                lines.append("[\(ago(entry.date, now: now))] User: \(clip(entry.heard))")
                if let answer = entry.answer, !answer.isEmpty { lines.append("Beluga: \(clip(answer))") }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// A word without its plural ending: "blueberries" and "blueberry" both
    /// give "blueberr", "gardens" gives "garden".
    static func stem(_ word: String) -> String {
        if word.count > 4, word.hasSuffix("ies") { return String(word.dropLast(3)) }
        if word.count > 3, word.hasSuffix("y") { return String(word.dropLast()) }
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    static func ago(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        if minutes < 60 * 24 { return "\(minutes / 60) h ago" }
        return "\(minutes / (60 * 24)) days ago"
    }

    static func clip(_ text: String, to limit: Int = 300) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}
