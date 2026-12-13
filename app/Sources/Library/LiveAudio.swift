import Foundation
import AVFoundation
import Speech

// MARK: - Live Transcriber

/// Captures the microphone with `AVAudioEngine`, reports audio levels for
/// pause detection, and transcribes speech live with partial results.
///
/// The audio engine runs for the whole conversation (so barge-in can be
/// detected while Beluga speaks). Recognition runs per turn:
/// `beginRecognition()` / `endRecognition()`.
///
/// Callbacks are delivered on the main queue.
final class LiveTranscriber {
    /// Latest partial (or final) transcript for the current turn.
    var onPartial: ((String) -> Void)?
    /// Audio level (RMS, 0…1) for each buffer.
    var onLevel: ((Float) -> Void)?
    /// Speech recognition failed for the current turn.
    var onRecognitionError: ((Error) -> Void)?
    /// Echo cancellation (Apple's voice processing) on the microphone. Off:
    /// on a Mac it turns the input into 9 channels that speech recognition
    /// cannot read, so nothing was heard (checked with `--listen-test`).
    var voiceProcessing = false
    /// The microphone format after setup, for diagnostics.
    private(set) var inputFormatDescription = ""

    private let audioEngine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let requestLock = NSLock()
    private(set) var isRunning = false
    /// Records the current turn to a WAV file (for a listening model).
    private var turnFile: AVAudioFile?
    private var turnFileURL: URL?

    /// Asks for speech-recognition and microphone permission.
    static func requestPermissions() async throws {
        let speechStatus = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            throw VoiceEngineError.speechAuthorizationDenied
        }
        let microphoneGranted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
        guard microphoneGranted else {
            throw VoiceEngineError.microphoneAccessDenied
        }
    }

    /// Starts the microphone. Call `beginRecognition()` to start a turn.
    func start() throws {
        guard !isRunning else { return }
        guard let recognizer, recognizer.isAvailable else {
            throw VoiceEngineError.speechRecognitionUnavailable
        }

        let input = audioEngine.inputNode
        // Echo cancellation, so Beluga's own voice does not trigger barge-in.
        try? input.setVoiceProcessingEnabled(voiceProcessing)

        let format = input.outputFormat(forBus: 0)
        inputFormatDescription = "\(format.sampleRate) Hz, \(format.channelCount) ch, voice processing \(input.isVoiceProcessingEnabled ? "on" : "off")"
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.requestLock.lock()
            self.request?.append(buffer)
            try? self.turnFile?.write(from: buffer)
            self.requestLock.unlock()
            let level = Self.rmsLevel(of: buffer)
            DispatchQueue.main.async {
                self.onLevel?(level)
            }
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

    /// Starts live recognition for a new turn.
    func beginRecognition() {
        endRecognition()
        guard let recognizer else { return }

        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            newRequest.requiresOnDeviceRecognition = true
        }

        requestLock.lock()
        request = newRequest
        requestLock.unlock()

        task = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
            if let error, result == nil {
                DispatchQueue.main.async {
                    guard let self, self.request === newRequest else { return }
                    self.onRecognitionError?(error)
                }
                return
            }
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            DispatchQueue.main.async {
                // Ignore results from a request that has already ended.
                guard let self, self.request === newRequest else { return }
                self.onPartial?(text)
            }
        }
    }

    /// Starts saving the microphone to a new WAV file. Replaces any
    /// recording in progress.
    func beginTurnRecording() {
        let format = audioEngine.inputNode.outputFormat(forBus: 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beluga-turn-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false
        ]
        let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        requestLock.lock()
        let old = turnFileURL
        turnFile = file
        turnFileURL = file == nil ? nil : url
        requestLock.unlock()
        if let old { try? FileManager.default.removeItem(at: old) }
    }

    /// Stops saving and returns the WAV file of the turn, if any. The
    /// caller deletes it.
    func endTurnRecording() -> URL? {
        requestLock.lock()
        let url = turnFileURL
        turnFile = nil
        turnFileURL = nil
        requestLock.unlock()
        return url
    }

    /// Ends recognition for the current turn. The microphone keeps running.
    func endRecognition() {
        requestLock.lock()
        let oldRequest = request
        request = nil
        requestLock.unlock()
        oldRequest?.endAudio()
        task?.cancel()
        task = nil
    }

    /// Stops the microphone and recognition.
    func stop() {
        endRecognition()
        if let url = endTurnRecording() {
            try? FileManager.default.removeItem(at: url)
        }
        guard isRunning else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        isRunning = false
    }

    /// Root mean square of the first channel, 0…1.
    static func rmsLevel(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<count {
            let sample = channel[index]
            sum += sample * sample
        }
        return (sum / Float(count)).squareRoot()
    }
}

// MARK: - Answer speakers

/// Speaks an answer sentence by sentence and can stop at once (barge-in).
/// Use from the main queue.
protocol AnswerSpeaker: AnyObject {
    func enqueue(_ text: String)
    func waitUntilDone() async
    func stopNow()
}

/// The speaker for a voice engine.
func makeSpeaker(for voice: VoiceEngine, speed: Double) -> AnswerSpeaker {
    switch voice {
    case .mac(let identifier):
        return SentenceSpeaker(voiceIdentifier: identifier, speed: speed)
    case .model(let client, let model, let name):
        return ModelSentenceSpeaker(client: client, model: model, voice: name, speed: speed)
    }
}

// MARK: - Mac voice

/// Speaks sentences one after another with `AVSpeechSynthesizer`.
final class SentenceSpeaker: NSObject, AnswerSpeaker, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var active = Set<ObjectIdentifier>()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let voice: AVSpeechSynthesisVoice?
    private let rate: Float

    /// `voiceIdentifier` nil: the system default voice.
    init(voiceIdentifier: String? = nil, speed: Double = VoiceSpeed.normal) {
        voice = voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
        rate = VoiceSpeed.macRate(for: speed)
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool {
        !active.isEmpty
    }

    /// Queues a sentence. Speech starts at once if nothing else is queued.
    func enqueue(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        if let voice { utterance.voice = voice }
        utterance.rate = rate
        active.insert(ObjectIdentifier(utterance))
        synthesizer.speak(utterance)
    }

    /// Waits until every queued sentence has been spoken (or stopped).
    func waitUntilDone() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                if self.active.isEmpty {
                    continuation.resume()
                } else {
                    self.waiters.append(continuation)
                }
            }
        }
    }

    /// Stops speaking now and drops the queue.
    func stopNow() {
        active.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        resumeWaiters()
    }

    private func finished(_ utterance: AVSpeechUtterance) {
        active.remove(ObjectIdentifier(utterance))
        if active.isEmpty {
            resumeWaiters()
        }
    }

    private func resumeWaiters() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.finished(utterance) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.finished(utterance) }
    }
}

// MARK: - Model voice

/// Speaks sentences with a text-to-speech model (`/v1/audio/speech`).
/// Each sentence's audio is requested as soon as it is queued, and played
/// in order with `AVAudioPlayer`. If a request fails, that sentence is
/// spoken with the Mac voice instead, so the answer is never lost.
final class ModelSentenceSpeaker: NSObject, AnswerSpeaker, AVAudioPlayerDelegate {
    private let client: OpenAICompatibleClient
    private let model: String
    private let voice: String?
    private let speed: Double
    private let fallback: SentenceSpeaker

    private var queue: [(text: String, audio: Task<Data, Error>)] = []
    private var player: AVAudioPlayer?
    private var isPlaying = false
    private var generation = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(client: OpenAICompatibleClient, model: String, voice: String?, speed: Double = VoiceSpeed.normal) {
        self.client = client
        self.model = model
        self.voice = voice
        self.speed = speed
        fallback = SentenceSpeaker(speed: speed)
    }

    func enqueue(_ text: String) {
        let client = client, model = model, voice = voice, speed = speed
        let audio = Task { try await client.speech(text: text, model: model, voice: voice, speed: speed) }
        queue.append((text, audio))
        playNextIfIdle()
    }

    func waitUntilDone() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                if self.queue.isEmpty && !self.isPlaying {
                    continuation.resume()
                } else {
                    self.waiters.append(continuation)
                }
            }
        }
    }

    func stopNow() {
        generation += 1
        queue.forEach { $0.audio.cancel() }
        queue.removeAll()
        player?.stop()
        player = nil
        isPlaying = false
        fallback.stopNow()
        resumeWaiters()
    }

    private func playNextIfIdle() {
        guard !isPlaying else { return }
        guard !queue.isEmpty else {
            resumeWaiters()
            return
        }
        let next = queue.removeFirst()
        isPlaying = true
        let current = generation
        Task { @MainActor in
            let data = try? await next.audio.value
            guard self.generation == current else { return }
            if let data, let player = try? AVAudioPlayer(data: data) {
                player.delegate = self
                self.player = player
                player.play()
            } else {
                self.fallback.enqueue(next.text)
                await self.fallback.waitUntilDone()
                guard self.generation == current else { return }
                self.isPlaying = false
                self.playNextIfIdle()
            }
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            guard player === self.player else { return }
            self.player = nil
            self.isPlaying = false
            self.playNextIfIdle()
        }
    }

    private func resumeWaiters() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}
