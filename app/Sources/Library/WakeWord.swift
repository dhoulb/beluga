import AVFoundation
import Foundation
import os

private let wakeLog = Logger(subsystem: "ai.beluga.app", category: "latency")

// MARK: - Wake word matching

/// Decides whether a short transcript starts with the wake word.
/// Pure, so it is unit tested.
public enum WakeWord {
    public static let defaultWord = "Beluga"

    /// Words people put before a wake word ("Hey Beluga", "OK Beluga").
    static let fillers: Set<String> = ["hey", "hi", "ok", "okay", "oh", "um", "uh"]

    /// True if `transcript` starts with `wakeWord`, after an optional filler.
    /// Spelling may be off by `tolerance(letters:)` letters ("Baluga"), and
    /// a word split in two counts ("Be luga"). The word must come first, so
    /// "I saw a beluga whale" does not count.
    public static func matches(_ transcript: String, wakeWord: String) -> Bool {
        let target = words(in: wakeWord)
        guard !target.isEmpty else { return false }
        var heard = words(in: transcript)
        // Skip fillers, unless the wake word itself starts with one.
        while let first = heard.first, fillers.contains(first), first != target.first {
            heard.removeFirst()
        }
        guard !heard.isEmpty else { return false }
        let wanted = target.joined()
        let allowed = tolerance(letters: wanted.count)
        // The same number of words, or one more (a word split in two).
        for count in [target.count, target.count + 1] where count <= heard.count {
            if editDistance(heard.prefix(count).joined(), wanted) <= allowed {
                return true
            }
        }
        return false
    }

    /// True if the wake word is anywhere in `transcript` as a call, not a
    /// description: "OK so, Beluga, what's the time" counts; "a beluga
    /// whale" and "the beluga" do not (Dave, 2026-12-14: wake word anywhere).
    public static func matchesAnywhere(_ transcript: String, wakeWord: String) -> Bool {
        let heard = words(in: transcript)
        guard !heard.isEmpty else { return false }
        for start in heard.indices {
            if start > 0, describers.contains(heard[start - 1]) { continue }
            // "a beluga" joined as one word is still "a beluga".
            if describers.contains(heard[start]) { continue }
            if matches(heard[start...].joined(separator: " "), wakeWord: wakeWord) {
                // Not "beluga whale(s)" or "beluga caviar".
                let next = heard.count > start + 1 ? heard[start + 1] : ""
                if notCalls.contains(next) { continue }
                return true
            }
        }
        return false
    }

    /// Words before the name that make it a description, not a call.
    static let describers: Set<String> = ["a", "the", "that", "this", "those", "these", "of", "baby", "white", "one", "two", "some", "many"]
    /// Words after the name that make it a description.
    static let notCalls: Set<String> = ["whale", "whales", "caviar", "sturgeon", "lentils", "is", "are", "was", "were", "swim", "swims"]

    /// The model that listens for the wake word: the Listening choice if it
    /// is a downloaded Parakeet or Whisper, else the "Automatic" pick. nil
    /// when neither is downloaded or whisper.cpp is missing (Mac speech
    /// would need the Speech permission and restarts every minute).
    public static func model(selectedID: String?, installedIDs: Set<String>, whisperCppInstalled: Bool) -> BuiltInModel? {
        guard whisperCppInstalled else { return nil }
        if let selectedID, installedIDs.contains(selectedID),
           let selected = BuiltInModels.model(id: selectedID), selected.engine != .kokoro {
            return selected
        }
        let auto = ModelCatalog.autoListeningID(builtInInstalled: installedIDs, whisperCppInstalled: true)
        return BuiltInModels.model(id: auto)
    }

    /// Letters that may differ: none up to 4 letters, then one per 5.
    /// Two for "Beluga" (6 letters) let "Bella" through, so it is one.
    public static func tolerance(letters: Int) -> Int {
        letters / 5
    }

    /// Lowercased words, letters and digits only.
    static func words(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    static func editDistance(_ first: String, _ second: String) -> Int {
        let a = Array(first), b = Array(second)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[b.count]
    }
}

// MARK: - Wake word listener

/// Listens for the wake word while Beluga is idle. Watches the microphone
/// level (almost free); when someone starts talking it transcribes the first
/// moments of speech with a built-in listening model (Parakeet or Whisper,
/// about 0.3 s) and checks for the wake word. Nothing leaves the Mac.
///
/// The audio of the burst that held the wake word is kept until
/// `takeAudio()`, so words said right after it ("Beluga, how far is the
/// moon?") are not lost. Use from the main queue.
public final class WakeWordListener {
    /// The wake word was heard. Call `takeAudio()` when the conversation's
    /// microphone is about to start.
    public var onWake: (() -> Void)?

    public var wakeWord: String
    public let model: BuiltInModel

    /// Speech kept from before the level rose, so the first syllable is not cut.
    static let preRollSeconds = 0.5
    /// Check this much speech if no pause comes first.
    static let checkAfterSeconds = 1.6
    /// The longest burst kept and checked again at its end, so the word can
    /// come later in a sentence.
    static let maxBurstSeconds = 10.0

    private let audioEngine = AVAudioEngine()
    private let detector = PauseDetector()
    private let lock = NSLock()
    private var sampleRate: Double = 48_000
    /// The last `preRollSeconds` of audio (while no burst is open).
    private var preRoll: [Float] = []
    /// The current burst of speech, pre-roll included.
    private var burst: [Float] = []
    private var inBurst = false
    private var checkedBurst = false
    /// The whole burst was checked at its end.
    private var checkedFull = false
    private var checking = false
    private var woke = false
    public private(set) var isRunning = false

    public init(wakeWord: String, model: BuiltInModel) {
        self.wakeWord = wakeWord
        self.model = model
    }

    /// Asks for the microphone (only), then starts listening.
    public func start() async throws {
        try await LiveTranscriber.requestPermissions(speech: false)
        try await MainActor.run { try self.startEngine() }
    }

    private func startEngine() throws {
        guard !isRunning else { return }
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        sampleRate = format.sampleRate
        detector.reset()
        resetBurst()
        woke = false
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            self.lock.lock()
            // Keep recording while a check runs, so a match keeps every word.
            if self.inBurst || self.woke || self.checking {
                self.burst.append(contentsOf: samples)
                // A rolling buffer: keep only the last few seconds of a long burst.
                let most = Int(self.sampleRate * Self.maxBurstSeconds)
                if !self.woke, self.burst.count > most { self.burst.removeFirst(self.burst.count - most) }
            } else {
                self.preRoll.append(contentsOf: samples)
                let keep = Int(self.sampleRate * Self.preRollSeconds)
                if self.preRoll.count > keep { self.preRoll.removeFirst(self.preRoll.count - keep) }
            }
            self.lock.unlock()
            let level = LiveTranscriber.rmsLevel(of: buffer)
            let time = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { self.handleLevel(level, at: time) }
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw VoiceEngineError.recordingFailed
        }
        isRunning = true
    }

    /// Stops listening and drops any audio.
    public func stop() {
        guard isRunning else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        isRunning = false
        lock.lock()
        resetBurst()
        woke = false
        lock.unlock()
    }

    /// Stops listening and returns the burst that held the wake word, and
    /// everything said since, for the conversation's first turn.
    public func takeAudio() -> (samples: [Float], sampleRate: Double) {
        lock.lock()
        let samples = burst
        lock.unlock()
        let rate = sampleRate
        stop()
        return (samples, rate)
    }

    private func resetBurst() {
        preRoll = []
        burst = []
        inBurst = false
        checkedBurst = false
        checkedFull = false
    }

    /// The room's background level, followed slowly, so steady noise (a fan,
    /// a TV) does not hold one burst open and hide the wake word.
    private var noiseFloor: Float = 0.005

    private func handleLevel(_ level: Float, at time: TimeInterval) {
        guard isRunning, !woke else { return }
        if level < noiseFloor {
            noiseFloor = max(level, 0.001)
        } else {
            noiseFloor += (level - noiseFloor) * 0.002
        }
        detector.threshold = max(0.015, noiseFloor * 3)
        switch detector.process(level: level, at: time) {
        case .speechStarted:
            lock.lock()
            if !inBurst {
                inBurst = true
                if !checking {
                    checkedBurst = false
                    checkedFull = false
                    burst = preRoll
                }
                preRoll = []
            }
            lock.unlock()
        case .shortPause:
            // A long burst was checked early on its start: check all of it
            // now, for a wake word later in the sentence.
            check(full: true)
            // The burst is over: start looking for the next one. A running
            // check keeps its audio until it answers.
            lock.lock()
            inBurst = false
            if !checking { burst = [] }
            lock.unlock()
            detector.reset()
        default:
            lock.lock()
            let long = inBurst && Double(burst.count) >= sampleRate * Self.checkAfterSeconds
            lock.unlock()
            if long { check() }
        }
    }

    /// Transcribes the current burst and looks for the word anywhere in it:
    /// its start once early (`full` false, 2 s, for speed), then all of it
    /// at its end if it was longer.
    private func check(full: Bool = false) {
        lock.lock()
        let early = !checkedBurst
        let longer = Double(burst.count) > sampleRate * 2
        let ready = inBurst && !checking && (early || (full && !checkedFull && longer))
        let samples = early ? Array(burst.prefix(Int(sampleRate * 2))) : burst
        if ready {
            checkedBurst = true
            if full || !longer { checkedFull = true }
            checking = true
        }
        lock.unlock()
        guard ready, !samples.isEmpty else { return }
        let rate = sampleRate, model = model, word = wakeWord, threshold = detector.threshold
        Task.detached(priority: .userInitiated) { [weak self] in
            let start = Date()
            var heard = ""
            if let url = LiveTranscriber.writeWAV(samples: samples, sampleRate: rate) {
                heard = (try? await WhisperCpp.transcribe(url, with: model)) ?? ""
                try? FileManager.default.removeItem(at: url)
            }
            let matched = WakeWord.matchesAnywhere(heard, wakeWord: word)
            wakeLog.log("Wake word check: \(matched ? "yes" : "no", privacy: .public) in \(Date().timeIntervalSince(start), format: .fixed(precision: 2)) s on \(Double(samples.count) / rate, format: .fixed(precision: 1)) s of audio, threshold \(threshold, format: .fixed(precision: 3)) for \"\(heard, privacy: .private)\"")
            await MainActor.run {
                guard let self else { return }
                self.lock.lock()
                self.checking = false
                if matched, self.isRunning {
                    self.woke = true
                } else if !self.inBurst {
                    self.burst = []
                }
                self.lock.unlock()
                if matched, self.isRunning { self.onWake?() }
            }
        }
    }
}
