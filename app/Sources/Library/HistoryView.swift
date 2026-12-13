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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundColor(.secondary)
            HistoryText(label: "You", text: entry.heard, color: .primary)
            if let answer = entry.answer {
                HistoryText(label: "Beluga", text: answer, color: .primary)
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
