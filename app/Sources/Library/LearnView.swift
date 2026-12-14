import SwiftUI

// MARK: - Learn tab

/// Every feature with a "Demo it!" button, and "Demo all" at the top (Stop
/// while a demo plays). Beluga announces each demo, a second voice says the
/// user's line, and Beluga answers live with the user's own settings.
struct LearnView: View {
    @ObservedObject var model: VoiceAssistantModel
    @ObservedObject var demo: DemoPlayer

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Learn what Beluga can do")
                        .font(.headline)
                    Text("Beluga plays each demo out loud with your own models and voice. Turn your sound up.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if demo.isPlaying {
                    Button("Stop") { demo.stop() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("Demo all") { model.playDemo(nil) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.isReady || model.isConversationActive)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if demo.isPlaying || demo.errorText != nil {
                captionBar
            }
            Divider()
            tryItHere
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(DemoScript.items) { item in
                        LearnRow(item: item, isCurrent: demo.currentID == item.id,
                                 canPlay: !demo.isPlaying && model.isReady && !model.isConversationActive) {
                            model.playDemo(item)
                        }
                        Divider()
                    }
                }
            }
            if !model.isReady {
                Divider()
                Text("Set up a runner and a Brain model in Models first.")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .padding(10)
            }
        }
        .frame(minWidth: 480, minHeight: 520)
    }

    /// A text box to play with: select text and say "make this nicer",
    /// or click in it and say "write this…". Edit demos use it too.
    private var tryItHere: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Try it here").font(.caption.weight(.semibold))
                Text("Click in the box or select text, press the hotkey, and say \u{201C}make this nicer\u{201D} or \u{201C}write this: …\u{201D}")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Reset") { model.playground.prepare(Playground.sample, selectAll: false) }
                    .controlSize(.small)
            }
            PlaygroundTextView(playground: model.playground)
                .frame(height: 70)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var captionBar: some View {
        HStack(alignment: .top, spacing: 8) {
            if let error = demo.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.red)
            } else {
                Text(demo.captionWho == "You" ? "🗣️" : "🐋")
                VStack(alignment: .leading, spacing: 2) {
                    Text(demo.captionWho).font(.caption).foregroundColor(.secondary)
                    Text(demo.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.08))
    }
}

/// One feature: title, what it shows, the line to say, and "Demo it!".
struct LearnRow: View {
    let item: DemoItem
    let isCurrent: Bool
    let canPlay: Bool
    let play: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.title).font(.body.weight(.semibold))
                    if isCurrent {
                        ProgressView().controlSize(.small)
                    }
                }
                Text(item.detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(item.lines, id: \.self) { line in
                    Text("\u{201C}\(line)\u{201D}")
                        .font(.callout.italic())
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            Button("Demo it!", action: play)
                .disabled(!canPlay)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(isCurrent ? Color.accentColor.opacity(0.08) : Color.clear)
    }
}
