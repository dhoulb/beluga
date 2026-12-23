import Foundation

// MARK: - Place

/// Where something is, as the Brain writes it (docs/tools.md, "Locations"):
/// one word for what is right here ("clipboard", "selection", "cursor"…), or
/// an object that names an app, window, tab, box or file.
public struct Place: Equatable {
    /// The places with a name of their own.
    public enum Spot: String, CaseIterable {
        case clipboard, selection, cursor, box, end, page, files, voice
        /// `data` only: every box of the form in front, or back to the Brain.
        case form, brain
    }

    /// A browser tab, by its title or its position.
    public enum Tab: Equatable {
        case named(String)
        case number(Int)
        case next, previous, last
        /// "Open a new tab".
        case new
    }

    /// The word, or "at" in an object.
    public var spot: Spot?
    public var app = ""
    public var window = ""
    public var tab: Tab?
    /// A text box, by its label.
    public var box = ""
    public var file = ""

    public init(_ spot: Spot? = nil, app: String = "", window: String = "", tab: Tab? = nil, box: String = "", file: String = "") {
        self.spot = spot
        self.app = app
        self.window = window
        self.tab = tab
        self.box = box
        self.file = file
    }

    /// Reads a word or an object. nil if it is neither.
    public static func parse(_ value: Any?) -> Place? {
        if let word = value as? String { return Spot(rawValue: word.lowercased()).map { Place($0) } }
        guard let object = value as? [String: Any], !object.isEmpty else { return nil }
        var place = Place()
        place.spot = (object["at"] as? String).flatMap { Spot(rawValue: $0.lowercased()) }
        place.app = object["app"] as? String ?? ""
        place.window = object["window"] as? String ?? ""
        place.box = object["box"] as? String ?? ""
        place.file = object["file"] as? String ?? ""
        if let number = (object["tab"] as? NSNumber)?.intValue {
            place.tab = .number(number)
        } else if let name = object["tab"] as? String, !name.isEmpty {
            switch name.lowercased() {
            case "next": place.tab = .next
            case "previous": place.tab = .previous
            case "last": place.tab = .last
            case "new", "new tab": place.tab = .new
            default: place.tab = .named(name)
            }
        }
        return place == Place() ? nil : place
    }

    /// One place or a list of them.
    public static func list(_ value: Any?) -> [Place] {
        if let many = value as? [Any] { return many.compactMap(parse) }
        return parse(value).map { [$0] } ?? []
    }

    /// True if Beluga must go somewhere first.
    public var isElsewhere: Bool { !app.isEmpty || !window.isEmpty || tab != nil || !box.isEmpty }

    /// Only an app is named, no spot in it: the thing
    /// is handed to the app, like dropping it on the app's icon.
    public var isHandOver: Bool { !app.isEmpty && spot == nil && box.isEmpty && tab == nil && window.isEmpty && file.isEmpty }

    /// Order for several targets: the clipboard can't fail, so it is first;
    /// then typing; reading out loud last (docs/tools.md, D12).
    var order: Int { self == Place(.clipboard) ? 0 : self == Place(.voice) ? 2 : 1 }

    /// "clipboard", "subject box in Mail", for the live log.
    public var summary: String {
        var parts: [String] = []
        if let spot { parts.append(spot.rawValue) }
        if !box.isEmpty { parts.append("\(box) box") }
        switch tab {
        case .named(let name)?: parts.append("\(name) tab")
        case .number(let number)?: parts.append("tab \(number)")
        case .next?: parts.append("next tab")
        case .previous?: parts.append("previous tab")
        case .last?: parts.append("last tab")
        case .new?: parts.append("new tab")
        case nil: break
        }
        if !window.isEmpty { parts.append("\(window) window") }
        if !app.isEmpty { parts.append(app) }
        if !file.isEmpty { parts.append(file) }
        return parts.joined(separator: " in ")
    }
}

// MARK: - Names

/// Matches the names people say to the names on screen.
public enum PlaceName {
    /// Lower-case words with no punctuation: "E-mail address *" → "email address".
    static func key(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "e-mail", with: "email").split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// A box label without "the", "my" and a final "box" or "field".
    static func boxKey(_ label: String) -> String {
        var words = key(label).split(separator: " ").map(String.init)
        while let first = words.first, ["the", "my", "your"].contains(first), words.count > 1 { words.removeFirst() }
        while let last = words.last, ["box", "field", "input", "line", "required", "optional"].contains(last), words.count > 1 { words.removeLast() }
        return words.joined(separator: " ")
    }

    /// The box a spoken label means: the whole label first, then the only
    /// one that has all the words, in their order, at its start or end
    /// ("message" → "Message body"; "search" → "Search Wikipedia"). "Name"
    /// never means "First name" when there is a "Last name" too. nil if none
    /// or several fit.
    public static func box(_ spoken: String, in labels: [String]) -> Int? {
        let wanted = boxKey(spoken)
        guard !wanted.isEmpty else { return nil }
        let keys = labels.map(boxKey)
        if let exact = keys.firstIndex(of: wanted) { return exact }
        let same = ["mail": "email", "telephone": "phone", "mobile": "phone", "phone number": "phone",
                    "email address": "email", "message body": "message", "body": "message"]
        let plain = { (key: String) in same[key] ?? key }
        let alike = keys.indices.filter { plain(keys[$0]) == plain(wanted) }
        if alike.count == 1 { return alike[0] }
        let near = keys.indices.filter { keys[$0].hasPrefix(wanted + " ") || keys[$0].hasSuffix(" " + wanted) || wanted.hasPrefix(keys[$0] + " ") && !keys[$0].isEmpty }
        return near.count == 1 ? near[0] : nil
    }

    /// The best title for a spoken name: the same, then starts with it, then
    /// holds all its words. Earlier titles win, so list the front window first.
    public static func title(_ spoken: String, in titles: [String]) -> Int? {
        let wanted = key(spoken)
        guard !wanted.isEmpty else { return nil }
        let keys = titles.map(key)
        if let same = keys.firstIndex(of: wanted) { return same }
        if let start = keys.firstIndex(where: { $0.hasPrefix(wanted + " ") }) { return start }
        if let inside = keys.firstIndex(where: { (" " + $0 + " ").contains(" " + wanted + " ") }) { return inside }
        let words = Set(wanted.split(separator: " "))
        return keys.firstIndex { words.isSubset(of: Set($0.split(separator: " "))) }
    }
}
