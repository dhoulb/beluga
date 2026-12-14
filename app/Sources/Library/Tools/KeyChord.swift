import Foundation

// MARK: - Key chord

/// One key press Beluga may send. Only whole chords from `allowed` exist:
/// there are no free modifiers, so a model can never build ⌘Q or ⌘W.
public struct KeyChord: Equatable, Hashable {
    /// Short name used in the tool line ("return", "cmd+a").
    public let name: String
    /// Carbon virtual key code (kVK_…).
    public let keyCode: UInt16
    /// Hold ⌘ while pressing.
    public let command: Bool
    /// Words the user says for it ("enter", "return").
    let spoken: [String]

    /// Every chord Beluga may press.
    public static let allowed: [KeyChord] = [
        KeyChord(name: "return", keyCode: 36, command: false, spoken: ["enter", "return"]),
        KeyChord(name: "tab", keyCode: 48, command: false, spoken: ["tab"]),
        KeyChord(name: "space", keyCode: 49, command: false, spoken: ["space"]),
        KeyChord(name: "delete", keyCode: 51, command: false, spoken: ["delete", "backspace"]),
        KeyChord(name: "escape", keyCode: 53, command: false, spoken: ["escape"]),
        KeyChord(name: "left", keyCode: 123, command: false, spoken: ["left"]),
        KeyChord(name: "right", keyCode: 124, command: false, spoken: ["right"]),
        KeyChord(name: "down", keyCode: 125, command: false, spoken: ["down"]),
        KeyChord(name: "up", keyCode: 126, command: false, spoken: ["up"]),
        KeyChord(name: "cmd+a", keyCode: 0, command: true, spoken: ["select all"]),
        KeyChord(name: "cmd+z", keyCode: 6, command: true, spoken: ["undo"]),
        KeyChord(name: "cmd+return", keyCode: 36, command: true, spoken: ["command enter", "command return"])
    ]

    /// The chord with this tool-line name, if allowed.
    public static func named(_ name: String) -> KeyChord? {
        let key = name.lowercased().replacingOccurrences(of: " ", with: "")
        let aliases = ["enter": "return", "esc": "escape", "backspace": "delete", "⌘a": "cmd+a", "⌘z": "cmd+z",
                       "command+a": "cmd+a", "command+z": "cmd+z", "cmd+enter": "cmd+return", "command+return": "cmd+return"]
        let canonical = aliases[key] ?? key
        return allowed.first { $0.name == canonical }
    }

    /// True if the user's words name this key ("press enter", "send it"
    /// for return), so the Brain can only press keys the user asked for.
    public func isNamed(in words: Set<String>) -> Bool {
        if name == "return", !words.isDisjoint(with: ["send", "submit", "post"]) { return true }
        return spoken.contains { Set(spokenWords($0)).isSubset(of: words) }
    }

    /// True if the user's own words ask to press return after typing
    /// ("send it", "post that", "press enter"). Sending can't be undone, so
    /// code checks this whatever the Brain wrote (2026-12-14: "Yeah, do it."
    /// got `"x":"send"` and a message went out in the Claude app).
    public static func userAsksToSend(_ words: String) -> Bool {
        named("return")?.isNamed(in: Set(spokenWords(words))) ?? false
    }

    /// Most keys in one turn.
    public static let maxPerTurn = 3

    /// "Press enter", "hit tab then enter", "select all": the whole turn is
    /// a key command. Returns the chords and the command words, or nil.
    static func spokenKeys(_ words: [String]) -> (chords: [KeyChord], command: String)? {
        var rest = words
        while let last = rest.last, ["please", "now", "thanks", "thank", "you"].contains(last) { rest.removeLast() }
        while let first = rest.first, ["please", "can", "could", "you", "just"].contains(first) { rest.removeFirst() }
        guard !rest.isEmpty else { return nil }
        let command = rest.joined(separator: " ")
        // "Send it" on its own presses return.
        if ["send", "send it", "send that", "send this"].contains(command), let send = named("return") {
            return ([send], command)
        }
        // "select all", "undo", "command enter" on their own.
        if let chord = allowed.first(where: { $0.spoken.contains(command) }), chord.command {
            return ([chord], command)
        }
        guard let verb = rest.first, ["press", "hit", "tap"].contains(verb) else { return nil }
        rest.removeFirst()
        var chords: [KeyChord] = []
        var index = 0
        while index < rest.count {
            let word = rest[index]
            if ["and", "then", "the", "key", "button", "arrow", "press", "hit"].contains(word) {
                index += 1
                continue
            }
            if index + 1 < rest.count, let chord = allowed.first(where: { $0.spoken.contains("\(word) \(rest[index + 1])") }) {
                chords.append(chord)
                index += 2
                continue
            }
            guard let chord = allowed.first(where: { $0.spoken.contains(word) }) else { return nil }
            chords.append(chord)
            index += 1
        }
        guard !chords.isEmpty, chords.count <= maxPerTurn else { return nil }
        return (chords, command)
    }

    /// True if the user's words name this chord, so a model cannot press a
    /// key the user never asked for.
    func isNamed(in text: String) -> Bool {
        let words = " " + spokenWords(text).joined(separator: " ") + " "
        return spoken.contains { words.contains(" \($0) ") } || (name == "return" && (words.contains(" enter ") || words.contains(" send ")))
    }
}
