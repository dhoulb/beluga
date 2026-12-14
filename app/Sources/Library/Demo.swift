import Foundation
import AVFoundation

// MARK: - Demo items

/// One feature in the Learn tab: Beluga announces it, then a second voice
/// says the user's lines out loud and Beluga answers them live.
public struct DemoItem: Identifiable, Equatable {
    public let id: String
    public let title: String
    /// What it shows, in the Learn tab.
    public let detail: String
    /// Beluga says this first.
    public let announce: String
    /// The user's lines, said by the demo voice, one turn each.
    public let lines: [String]
    /// Text put in the "Try it here" box first (focused), nil for none.
    public let playgroundText: String?
    /// Select all of that text first ("make this nicer").
    public let selectAll: Bool

    public init(id: String, title: String, detail: String, announce: String, lines: [String],
                playgroundText: String? = nil, selectAll: Bool = false) {
        self.id = id
        self.title = title
        self.detail = detail
        self.announce = announce
        self.lines = lines
        self.playgroundText = playgroundText
        self.selectAll = selectAll
    }
}

public enum DemoScript {
    /// Said before "Demo all".
    public static let intro = "Hi, I'm Beluga. I run entirely on this Mac, so nothing you say leaves it. Here's what I can do. Another voice will play you."
    /// Said after "Demo all".
    public static let outro = "That's the tour. Press the hotkey, or say Beluga, and talk to me."

    public static let items: [DemoItem] = [
        DemoItem(id: "question", title: "Ask a question",
                 detail: "Short spoken answers, one or two sentences.",
                 announce: "First, a plain question. I answer in a sentence or two.",
                 lines: ["What's the capital of France?"]),
        DemoItem(id: "followup", title: "Follow-up questions",
                 detail: "Beluga remembers the conversation.",
                 announce: "I remember the conversation, so you can follow up.",
                 lines: ["How tall is the Eiffel Tower?", "And how old is it?"]),
        DemoItem(id: "facts", title: "Quick maths and units",
                 detail: "Sums, conversions and facts.",
                 announce: "I'm good for quick sums and conversions.",
                 lines: ["How many grams are in a pound?"]),
        DemoItem(id: "timer", title: "Timers",
                 detail: "Timers sit beside the notch and count down.",
                 announce: "Timers sit next to the notch and count down. Watch the top of the screen.",
                 lines: ["Set a timer for one minute for the tea.", "Cancel the tea timer."]),
        DemoItem(id: "askback", title: "Beluga asks back",
                 detail: "If a detail is missing, Beluga asks, then listens for the answer.",
                 announce: "If I need a detail, I ask for it, then listen for your answer.",
                 lines: ["Remind me to call Sam.", "At six pm."]),
        DemoItem(id: "copy", title: "Copy your words",
                 detail: "\u{201C}Copy this\u{201D} copies exactly what you say, without the command.",
                 announce: "Say copy this, and I copy your words to the clipboard, without the command.",
                 lines: ["Copy this: buy milk, eggs and bread."]),
        DemoItem(id: "write", title: "Write and copy",
                 detail: "Beluga writes something for you and copies it.",
                 announce: "I can also write something for you and copy it.",
                 lines: ["Write a short birthday message for Grandma and copy it."]),
        DemoItem(id: "edit", title: "Edit this",
                 detail: "Select text anywhere and say how to change it. Try it in the box above.",
                 announce: "Select some text, then tell me how to change it. Watch the box at the top.",
                 lines: ["Make this nicer."], playgroundText: Playground.sample, selectAll: true),
        DemoItem(id: "type", title: "Type where you are",
                 detail: "\u{201C}Write this\u{201D} types your words at the cursor, in any app.",
                 announce: "I can type for you, right where your cursor is.",
                 lines: ["Write this: see you at six, I'll bring snacks."], playgroundText: ""),
        DemoItem(id: "more", title: "A bit more",
                 detail: "Change the last thing Beluga wrote.",
                 announce: "Not quite right? Ask me to change what I just wrote.",
                 lines: ["Write this: thanks for dinner.", "Make it a bit more enthusiastic."], playgroundText: ""),
        DemoItem(id: "cleanup", title: "Clean up messy speech",
                 detail: "Ums and repeats removed, then copied.",
                 announce: "Messy speech? I can tidy it up before I copy it.",
                 lines: ["Clean this up and copy it: um so basically the meeting is like moved to Thursday, I think, at ten."]),
        DemoItem(id: "go", title: "Open apps, sites and searches",
                 detail: "\u{201C}Open Chrome\u{201D}, \u{201C}go to google.com\u{201D}, \u{201C}search for…\u{201D}, \u{201C}open a new tab\u{201D}.",
                 announce: "I can open apps and websites, and search the web for you.",
                 lines: ["Search for flights to Cyprus."]),
        DemoItem(id: "joke", title: "Have fun",
                 detail: "Jokes and chat, with emoji reactions in the notch.",
                 announce: "And I can be fun too.",
                 lines: ["Tell me a joke."]),
        DemoItem(id: "stop", title: "Stop listening",
                 detail: "\u{201C}Off\u{201D} or \u{201C}stop listening\u{201D} ends the conversation.",
                 announce: "When you're done, just say off.",
                 lines: ["Beluga, off."]),
    ]
}

// MARK: - Demo player

/// Plays demos out loud: Beluga's announcement in its own voice, each user
/// line in a second Mac voice (heard by the user and transcribed by
/// Beluga's real listening model), then Beluga's live answer. Demo turns
/// stay out of History. Timers a demo sets are removed after it.
public final class DemoPlayer: NSObject, ObservableObject {
    @Published public private(set) var isPlaying = false
    /// The demo running now, nil between demos.
    @Published public private(set) var currentID: String?
    /// "You" or "Beluga", and what they said, for the Learn tab.
    @Published public private(set) var captionWho = ""
    @Published public private(set) var caption = ""
    @Published public private(set) var errorText: String?
    /// What was heard and answered in each demo, for `--demo-test`.
    public var log: [String] = []

    /// Set by the model.
    weak var engine: ConversationEngine?
    var timers: TimerStore?
    var playground: Playground?
    /// Called when a demo starts or ends (the model pauses the wake word).
    var onPlayingChange: ((Bool) -> Void)?

    private var task: Task<Void, Never>?
    /// The user's clipboard before the demos, put back when they end, so
    /// the copy demos never leave their text behind.
    private var savedClipboard: [[String: Data]]?
    private var player: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()

    public override init() {
        super.init()
    }

    /// Plays one demo, or all of them (with an intro and an outro).
    public func play(_ item: DemoItem? = nil) {
        guard !isPlaying, let engine else { return }
        isPlaying = true
        errorText = nil
        savedClipboard = engine.tools.clipboard.snapshot()
        onPlayingChange?(true)
        log = []
        engine.onScriptedAnswer = { [weak self] answer in
            self?.captionWho = "Beluga"
            self?.caption = answer
            self?.log.append("  Beluga: \(answer)")
        }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let item {
                    try await self.run(item, engine: engine)
                } else {
                    try await self.say(DemoScript.intro, engine: engine)
                    for item in DemoScript.items {
                        try Task.checkCancellation()
                        try await self.run(item, engine: engine)
                        try await Task.sleep(nanoseconds: 800_000_000)
                    }
                    try await self.say(DemoScript.outro, engine: engine)
                }
            } catch is CancellationError {
            } catch {
                self.errorText = error.localizedDescription
            }
            self.finish()
        }
    }

    /// Stops at once.
    public func stop() {
        guard isPlaying else { return }
        task?.cancel()
        player?.stop()
        engine?.stop()
        finish()
    }

    @MainActor
    private func run(_ item: DemoItem, engine: ConversationEngine) async throws {
        currentID = item.id
        log.append("[\(item.id)]")
        let timersBefore = Set(timers?.items.map(\.id) ?? [])
        defer {
            if let timers {
                timers.remove(ids: Set(timers.items.map(\.id)).subtracting(timersBefore))
            }
        }
        try await say(item.announce, engine: engine)
        if let text = item.playgroundText { playground?.prepare(text, selectAll: item.selectAll) }
        for line in item.lines {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 400_000_000)
            captionWho = "You"
            caption = line
            engine.show(OverlayEmoji.listening, motion: .listening)
            let audio = await renderLine(line, engine: engine)
            if let audio { await playAudio(audio) }
            try Task.checkCancellation()
            let heard = try await engine.runScripted(line, audio: audio)
            if let audio { try? FileManager.default.removeItem(at: audio) }
            if heard != line, captionWho == "You" { caption = heard }
            log.insert("  You: \(heard)", at: max(log.count - (captionWho == "Beluga" ? 1 : 0), 0))
        }
    }

    @MainActor
    private func say(_ text: String, engine: ConversationEngine) async throws {
        try Task.checkCancellation()
        captionWho = "Beluga"
        caption = text
        try await engine.say(text)
    }

    /// Used from the main queue, like the rest of the class.
    private func finish() {
        if let savedClipboard, let engine { engine.tools.clipboard.restore(savedClipboard) }
        savedClipboard = nil
        task = nil
        isPlaying = false
        currentID = nil
        onPlayingChange?(false)
    }

    @MainActor
    private func playAudio(_ url: URL) async {
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        self.player = player
        player.play()
        let seconds = player.duration + 0.15
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: Demo voice

    /// The user's lines in a voice of the other gender from Beluga's, so the
    /// two are easy to tell apart (Dave, 2026-12-14). Kokoro: Michael for a
    /// female Beluga voice, Heart for a male one. A Mac voice: the best
    /// English Mac voice of the other gender.
    @MainActor
    private func renderLine(_ text: String, engine: ConversationEngine) async -> URL? {
        guard let stack = try? await engine.stackProvider() else { return await Self.render(text, macVoice: nil) }
        switch stack.voice {
        case .model(let client, let model, let voice):
            let other = Self.otherKokoroVoice(voice)
            if let data = try? await client.speech(text: text, model: model, voice: other, speed: 1) {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("beluga-demo-\(UUID().uuidString).wav")
                if (try? data.write(to: url)) != nil { return url }
            }
            return await Self.render(text, macVoice: nil)
        case .mac(let identifier):
            return await Self.render(text, macVoice: Self.otherMacVoice(identifier))
        }
    }

    /// A Kokoro voice of the other gender ("af_heart" → "am_michael").
    static func otherKokoroVoice(_ voice: String?) -> String {
        let name = voice ?? KokoroVoices.defaultID
        let isMale = name.count > 1 && Array(name)[1] == "m"
        return isMale ? "af_heart" : "am_michael"
    }

    /// The best English Mac voice of the other gender from `identifier`.
    static func otherMacVoice(_ identifier: String?) -> AVSpeechSynthesisVoice? {
        let current = identifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        let others = english.filter { $0.gender != current?.gender && $0.gender != .unspecified }
        return (others.isEmpty ? english.filter { $0.identifier != current?.identifier } : others)
            .max { $0.quality.rawValue < $1.quality.rawValue }
    }

    /// Says `text` in the demo voice into a WAV file (nil if it fails).
    static func render(_ text: String, macVoice: AVSpeechSynthesisVoice?) async -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("beluga-demo-\(UUID().uuidString).wav")
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = macVoice ?? AVSpeechSynthesisVoice(language: "en-US")
        let synthesizer = AVSpeechSynthesizer()
        let box = RenderBox()
        let wrote: Bool = await withCheckedContinuation { continuation in
            box.continuation = continuation
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    box.finish(box.file != nil)
                    return
                }
                if box.file == nil {
                    box.file = try? AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                                commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                }
                try? box.file?.write(from: pcm)
            }
            // Some voices never send the empty last buffer.
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { box.finish(box.file != nil) }
        }
        box.file = nil
        _ = synthesizer
        return wrote ? url : nil
    }
}

/// Holds the file and resumes the continuation once.
private final class RenderBox {
    var file: AVAudioFile?
    var continuation: CheckedContinuation<Bool, Never>?
    private let lock = NSLock()

    func finish(_ value: Bool) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
