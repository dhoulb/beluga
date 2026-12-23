import Foundation

// MARK: - Window text

/// Collects the words of an Accessibility tree, depth first, within limits
/// (Dave, 2026-12-14: about 200,000 characters, 20,000 elements, 300 ms).
/// Generic over the element, so tests use a fake tree.
public enum WindowText {
    public struct Limits {
        public var characters = 200_000
        public var elements = 20_000
        public var seconds: TimeInterval = 0.3
        public init() {}
    }

    /// Roles after which a new line starts.
    static let blockRoles: Set<String> = ["AXGroup", "AXHeading", "AXParagraph", "AXRow", "AXCell", "AXList",
                                          "AXListItem", "AXTextArea", "AXScrollArea", "AXSplitGroup", "AXLayoutArea"]

    public static func collect<Node>(root: Node, children: (Node) -> [Node], role: (Node) -> String,
                                     value: (Node, String) -> String?, limits: Limits = Limits(),
                                     clock: () -> Date = Date.init) -> String {
        let started = clock()
        var out = ""
        var visited = 0
        // A stack of (node, leaving): leaving marks the end of a block.
        var stack: [(Node, Bool, String)] = [(root, false, "")]
        while let (node, leaving, nodeRole) = stack.popLast() {
            if leaving {
                if blockRoles.contains(nodeRole), !out.hasSuffix("\n") { out += "\n" }
                continue
            }
            visited += 1
            if visited > limits.elements || out.count > limits.characters { break }
            if visited % 200 == 0, clock().timeIntervalSince(started) > limits.seconds { break }
            let kind = role(node)
            if let text = value(node, kind)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                if !out.isEmpty, !out.hasSuffix("\n") { out += " " }
                out += text
                // A text area's value is its whole text: no need to look inside.
                if kind == "AXTextArea" || kind == "AXTextField" { out += "\n"; continue }
            }
            stack.append((node, true, kind))
            for child in children(node).reversed() { stack.append((child, false, "")) }
        }
        let lines = out.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return String(lines.joined(separator: "\n").prefix(limits.characters))
    }

    /// The last `count` lines with words of a terminal's text.
    public static func lastLines(_ text: String, count: Int = 40) -> String {
        let lines = text.components(separatedBy: .newlines)
        let end = (lines.lastIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? -1) + 1
        return lines[max(0, end - count)..<end].joined(separator: "\n")
    }
}
