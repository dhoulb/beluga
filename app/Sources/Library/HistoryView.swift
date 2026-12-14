import SwiftUI
import AppKit

// MARK: - History window

/// Past turns, newest first: what Beluga heard and its answer or the error,
/// each with a Copy button. Kept on this Mac only.
struct HistoryView: View {
    @ObservedObject var history: HistoryStore
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(summary)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Clear all…") { confirmClear = true }
                    .disabled(history.entries.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            if !history.pendingSteps.isEmpty {
                // The turn in progress: steps before its words are final.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Now")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    HistorySteps(steps: history.pendingSteps)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.06))
                Divider()
            }
            if history.entries.isEmpty {
                Text("Nothing yet. What you say to Beluga shows here.")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(history.entries) { entry in
                            HistoryRow(entry: entry)
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(minWidth: 420, minHeight: 300)
        .confirmationDialog("Delete all history?", isPresented: $confirmClear) {
            Button("Delete all", role: .destructive) { history.clear() }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private var summary: String {
        let count = history.entries.count
        let turns = count == 1 ? "1 turn" : "\(count) turns"
        return "\(turns), kept on this Mac only (last \(HistoryStore.limit))"
    }
}

/// One turn in the History window.
struct HistoryRow: View {
    let entry: HistoryEntry
    /// Recent turns show their steps open, for watching live tests.
    @State private var showSteps: Bool

    init(entry: HistoryEntry) {
        self.entry = entry
        _showSteps = State(initialValue: Date().timeIntervalSince(entry.date) < 10 * 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundColor(.secondary)
            HistoryText(label: "You", text: entry.heard, color: .primary)
            if let answer = entry.answer {
                HistoryText(label: "Beluga", text: answer, color: .primary)
            }
            if let steps = entry.steps, !steps.isEmpty {
                DisclosureGroup(isExpanded: $showSteps) {
                    HistorySteps(steps: steps)
                } label: {
                    Text("Steps (\(steps.count))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.leading, 56)
            }
            if let attachments = entry.attachments, !attachments.isEmpty {
                HStack(spacing: 6) {
                    ForEach(attachments) { HistoryChip(attachment: $0) }
                }
                .padding(.leading, 56)
            }
            if let error = entry.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// A labelled piece of text with a Copy button.
struct HistoryText: View {
    let label: String
    let text: String
    let color: Color
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: 48, alignment: .leading)
            Text(text.isEmpty ? "Nothing" : text)
                .foregroundColor(text.isEmpty ? .secondary : color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
            }
            .controlSize(.small)
            .disabled(text.isEmpty)
        }
    }
}

/// A file or text a turn used. A file opens in Finder; a text opens, with Copy.
struct HistoryChip: View {
    let attachment: HistoryAttachment

    var body: some View {
        HStack(spacing: 4) {
            Button {
                let url = URL(fileURLWithPath: attachment.path)
                if attachment.kind == .file {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label(attachment.title, systemImage: attachment.kind == .file ? "doc" : "text.alignleft")
                    .lineLimit(1)
            }
            .disabled(attachment.path.isEmpty)
            if attachment.kind == .text, !attachment.path.isEmpty {
                Button("Copy") {
                    if let text = try? String(contentsOfFile: attachment.path, encoding: .utf8) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
            }
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
    }
}

/// The live log of a turn: each step with its time from the first one.
struct HistorySteps: View {
    let steps: [HistoryStep]

    var body: some View {
        let start = steps.first?.date ?? Date()
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .top, spacing: 6) {
                    Text(String(format: "+%.1fs", step.date.timeIntervalSince(start)))
                        .foregroundColor(.secondary)
                        .frame(width: 48, alignment: .trailing)
                    Text(step.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.system(.caption, design: .monospaced))
        .textSelection(.enabled)
    }
}
