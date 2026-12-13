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

    private let audioEngine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let requestLock = NSLock()
    private(set) var isRunning = false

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
        try? input.setVoiceProcessingEnabled(true)

        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.requestLock.lock()
            self.request?.append(buffer)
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

        task = recognizer.recognitionTask(with: newRequest) { [weak self] result, _ in
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            DispatchQueue.main.async {
                // Ignore results from a request that has already ended.
                guard let self, self.request === newRequest else { return }
                self.onPartial?(text)
            }
        }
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

// MARK: - Sentence Speaker

/// Speaks sentences one after another with `AVSpeechSynthesizer`, and can
/// stop at once (barge-in). Use from the main queue.
final class SentenceSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var active = Set<ObjectIdentifier>()
    private var waiters: [CheckedContinuation<Void, Never>] = []

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool {
        !active.isEmpty
    }

    /// Queues a sentence. Speech starts at once if nothing else is queued.
    func enqueue(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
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
