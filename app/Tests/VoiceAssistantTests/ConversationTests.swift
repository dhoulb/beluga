import XCTest
@testable import VoiceAssistantLibrary

// MARK: - Emotion model

final class EmotionModelTests: XCTestCase {
    func testParsesTurnAndEmoji() {
        let result = EmotionModel.parse(#"{"turn":"respond","emotion":"💀"}"#)
        XCTAssertEqual(result, EmotionResult(turn: .respond, emoji: "💀"))
    }

    func testMalformedReplyFallsBackToContinue() {
        let result = EmotionModel.parse("not json")
        XCTAssertEqual(result, EmotionResult(turn: .continue, emoji: EmotionModel.fallbackEmoji))
    }

    func testUnknownTurnIsContinue() {
        XCTAssertEqual(EmotionModel.parse(#"{"turn":"maybe","emotion":"👍"}"#).turn, .continue)
    }

    func testAcceptsAnySingleEmoji() {
        for emoji in ["🐶", "🚀", "❤️", "👂", "😭", "🫠", "👍🏽", "🏳️‍🌈"] {
            XCTAssertEqual(EmotionModel.sanitizeEmoji(emoji), emoji, "\(emoji) should be accepted")
        }
    }

    func testRejectsTextDigitsAndMultipleEmojis() {
        for value in ["", "ok", "1", "#", "👍👍", "👍 nice"] {
            XCTAssertEqual(EmotionModel.sanitizeEmoji(value), EmotionModel.fallbackEmoji, "\(value) should be rejected")
        }
    }

    func testThinkingFaceBecomesThoughtBubble() {
        XCTAssertEqual(EmotionModel.sanitizeEmoji("🤔"), "💭")
    }

    func testUserMessageIncludesContext() {
        let message = EmotionModel.makeUserMessage(transcript: "so anyway", lastUser: "hi", lastAssistant: "hello")
        XCTAssertTrue(message.contains("User: hi"))
        XCTAssertTrue(message.contains("so anyway"))
    }
}

// MARK: - Pause detector

final class PauseDetectorTests: XCTestCase {
    private func makeDetector() -> PauseDetector {
        PauseDetector(threshold: 0.1, timings: PauseTimings(shortPause: 0.4, longSilence: 2.0))
    }

    func testSilenceBeforeSpeechFiresNothing() {
        let detector = makeDetector()
        XCTAssertNil(detector.process(level: 0, at: 0))
        XCTAssertNil(detector.process(level: 0, at: 5))
        XCTAssertFalse(detector.heardSpeech)
    }

    func testSpeechThenShortPauseThenLongSilence() {
        let detector = makeDetector()
        XCTAssertEqual(detector.process(level: 0.5, at: 0), .speechStarted)
        XCTAssertNil(detector.process(level: 0.5, at: 0.5))
        XCTAssertNil(detector.process(level: 0, at: 0.7))
        XCTAssertEqual(detector.process(level: 0, at: 0.95), .shortPause)
        XCTAssertNil(detector.process(level: 0, at: 1.5))
        XCTAssertEqual(detector.process(level: 0, at: 2.6), .longSilence)
        XCTAssertNil(detector.process(level: 0, at: 4))
    }

    func testSmallDipsDoNotRestartSpeech() {
        let detector = makeDetector()
        XCTAssertEqual(detector.process(level: 0.5, at: 0), .speechStarted)
        XCTAssertNil(detector.process(level: 0, at: 0.05))
        XCTAssertNil(detector.process(level: 0.5, at: 0.1))
    }

    func testSpeechAfterPauseStartsAgain() {
        let detector = makeDetector()
        _ = detector.process(level: 0.5, at: 0)
        XCTAssertEqual(detector.process(level: 0, at: 0.5), .shortPause)
        XCTAssertEqual(detector.process(level: 0.5, at: 0.8), .speechStarted)
        XCTAssertEqual(detector.process(level: 0, at: 1.3), .shortPause)
    }

    func testRespondAfterPausesChoices() {
        XCTAssertEqual(PauseTimings.pauseChoices, [0, 4, 8, 12])
        XCTAssertNil(PauseTimings.afterPause(seconds: 0).longSilence)
        XCTAssertEqual(PauseTimings.afterPause(seconds: 8).longSilence, 8)
        XCTAssertEqual(PauseTimings.pauseLabel(seconds: 0), "Off")
        XCTAssertEqual(PauseTimings.pauseLabel(seconds: 12), "12 sec")
    }

    func testNoLongSilenceWhenPausesAreOff() {
        let detector = PauseDetector(threshold: 0.1, timings: .afterPause(seconds: 0))
        XCTAssertEqual(detector.process(level: 0.5, at: 0), .speechStarted)
        XCTAssertEqual(detector.process(level: 0, at: 0.5), .shortPause)
        XCTAssertNil(detector.process(level: 0, at: 60))
    }
}

// MARK: - Sentence splitter

final class SentenceSplitterTests: XCTestCase {
    func testSplitsStreamedSentences() {
        var splitter = SentenceSplitter()
        XCTAssertEqual(splitter.append("Paris is the cap"), [])
        XCTAssertEqual(splitter.append("ital. It has 2.1 mil"), ["Paris is the capital."])
        XCTAssertEqual(splitter.append("lion people! Nice?"), ["It has 2.1 million people!"])
        XCTAssertEqual(splitter.flush(), "Nice?")
        XCTAssertNil(splitter.flush())
    }

    func testFirstPieceEndsAtAClauseOnly() {
        var splitter = SentenceSplitter()
        XCTAssertEqual(splitter.append("Yes, it is"), [], "Too short to speak on its own")
        splitter = SentenceSplitter()
        XCTAssertEqual(splitter.append("Cut the avocado lengthwise, then twist"),
                       ["Cut the avocado lengthwise,"])
        XCTAssertEqual(splitter.append(" it open, and lift out the stone. Done"),
                       ["then twist it open, and lift out the stone."], "Only the first piece splits at a comma")
        XCTAssertEqual(splitter.flush(), "Done")
    }

    func testNewlineEndsSentence() {
        var splitter = SentenceSplitter()
        XCTAssertEqual(splitter.append("One\nTwo"), ["One"])
        XCTAssertEqual(splitter.flush(), "Two")
    }
}

// MARK: - Prompts

final class PromptTests: XCTestCase {
    func testPromptsDoNotUseThinkingFace() {
        XCTAssertFalse(SystemPrompts.emotion.contains("🤔 thinking"))
        XCTAssertTrue(SystemPrompts.emotion.contains("💭"))
    }
}

final class AnswerDraftTests: XCTestCase {
    func testSameWordsIgnoresCaseAndPunctuation() {
        XCTAssertTrue(AnswerDraft.sameWords("what fruit has its seeds on the outside", "What fruit has its seeds on the outside?"))
        XCTAssertFalse(AnswerDraft.sameWords("what fruit has its seeds", "What fruit has its seeds on the outside?"))
    }

    func testDraftKeepsPiecesUntilRead() async throws {
        let source = AsyncThrowingStream<String, Error> { continuation in
            continuation.yield("Straw")
            continuation.yield("berries.")
            continuation.finish()
        }
        let draft = AnswerDraft(question: "q", source: source)
        try await Task.sleep(nanoseconds: 50_000_000)
        var text = ""
        for try await piece in draft.stream { text += piece }
        XCTAssertEqual(text, "Strawberries.")
    }

    func testBrainMessagesIncludeTheLastExchange() {
        let messages = ConversationEngine.brainMessages(question: "And Mars?", lastUser: "How far is the moon?", lastAssistant: "About 384,000 km.")
        XCTAssertEqual(messages.map { $0["role"] }, ["user", "assistant", "user"])
        XCTAssertEqual(messages.last?["content"], "And Mars?")
    }
}
