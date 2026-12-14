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
        let messages = ConversationEngine.brainMessages(question: "And Mars?", history: [.init(user: "How far is the moon?", assistant: "About 384,000 km.")])
        XCTAssertEqual(messages.map { $0["role"] }, ["user", "assistant", "user"])
        XCTAssertEqual(messages.last?["content"], "And Mars?")
    }
}

final class TurnAudioTests: XCTestCase {
    func testWAVHeaderAndSamples() {
        let data = LiveTranscriber.wavData(samples: [0, 1, -1], sampleRate: 16_000)
        XCTAssertEqual(data.count, 44 + 6)
        XCTAssertEqual(String(decoding: data[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
        let rate = data[24..<28].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        XCTAssertEqual(UInt32(littleEndian: rate), 16_000)
        let loud = data[46..<48].withUnsafeBytes { $0.loadUnaligned(as: Int16.self) }
        XCTAssertEqual(Int16(littleEndian: loud), Int16.max)
    }
}

final class TurnRuleTests: XCTestCase {
    func testRulesBeforeTheModel() {
        let respond = ["What fruit has its seeds on the outside?", "What fruit has it seeds on the outside", "Tell me how to prepare an avocado",
                       "How far away is the moon", "Who won the world cup in 2018", "Set a reminder for tomorrow", "Can you give me a recipe for pancakes"]
        for text in respond {
            XCTAssertEqual(EmotionModel.decideTurn(transcript: text, model: .continue), .respond, text)
        }
        let hanging = ["So I was thinking about", "What fruit has its", "Can you tell me how to", "I went to the shops and",
                       "Um so the thing is", "My favourite colour is blue because", "Tell me about the"]
        for text in hanging {
            XCTAssertEqual(EmotionModel.decideTurn(transcript: text, model: .respond), .continue, text)
        }
        XCTAssertEqual(EmotionModel.decideTurn(transcript: "I just got promoted", model: .respond), .respond, "Model decides statements")
        XCTAssertEqual(EmotionModel.decideTurn(transcript: "I just got promoted", model: .continue), .continue)
        XCTAssertEqual(EmotionModel.decideTurn(transcript: "", model: .respond), .continue)
    }

    func testMemoryTrimsByTokensInBlocks() {
        var memory = ConversationMemory()
        // About 30 tokens an exchange: 1 ms a token allows 4,000, then cuts to 2,000.
        let long = String(repeating: "word ", count: 10)
        var trims = 0
        for index in 1...200 where memory.add(user: "Q\(index) " + long, assistant: "A\(index) " + long, msPerToken: 1) {
            trims += 1
            XCTAssertLessThanOrEqual(memory.tokenCount, 2000)
            XCTAssertGreaterThan(memory.tokenCount, 1900)
        }
        XCTAssertGreaterThan(trims, 0)
        XCTAssertLessThan(trims, 10, "The cache breaks once in a while, not every turn")
        XCTAssertTrue(memory.exchanges.last?.user.hasPrefix("Q200") ?? false)
        XCTAssertFalse(memory.add(user: "  ", assistant: "ignored"))
        let messages = ConversationEngine.brainMessages(question: "Next", history: memory.exchanges)
        XCTAssertEqual(messages.count, memory.exchanges.count * 2 + 1)
        XCTAssertEqual(messages.last?["content"], "Next")
    }

    func testTrimSizeFollowsTheMacsSpeed() {
        XCTAssertEqual(ConversationMemory.limits(msPerToken: 1).trimTo, 2000)
        XCTAssertEqual(ConversationMemory.limits(msPerToken: 1).limit, 4000)
        XCTAssertEqual(ConversationMemory.limits(msPerToken: 4).trimTo, 500, "A slow Mac trims sooner")
        XCTAssertEqual(ConversationMemory.limits(msPerToken: 0.1).trimTo, 4000, "A fast Mac still has a cap")
        // A long exchange alone is kept: the newest exchange is never dropped.
        var memory = ConversationMemory()
        XCTAssertTrue(memory.add(user: String(repeating: "x", count: 30_000), assistant: "OK", msPerToken: 1))
        XCTAssertEqual(memory.exchanges.count, 1)
    }

    func testTokenEstimate() {
        // English is about 3.85 bytes a token; the estimate counts a little high.
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 20)
        let estimate = ConversationMemory.tokens(in: text)
        XCTAssertGreaterThan(estimate, text.utf8.count / 4)
        XCTAssertLessThan(estimate, text.utf8.count / 3)
    }

    func testPromptSpeedLearnsFromTimings() {
        let speed = PromptSpeed()
        XCTAssertEqual(speed.msPerToken, PromptSpeed.defaultMsPerToken)
        speed.record(PromptTiming(tokens: 50, milliseconds: 500))
        XCTAssertEqual(speed.msPerToken, PromptSpeed.defaultMsPerToken, "Short prompts are ignored")
        speed.record(PromptTiming(tokens: 1000, milliseconds: 3000))
        XCTAssertEqual(speed.msPerToken, 3, accuracy: 0.001)
        speed.record(PromptTiming(tokens: 1000, milliseconds: 1000))
        XCTAssertEqual(speed.msPerToken, 2, accuracy: 0.001)
    }

    func testParsePromptTiming() {
        let data = Data(#"{"choices":[],"timings":{"prompt_n":812,"prompt_ms":845.5,"cache_n":400}}"#.utf8)
        XCTAssertEqual(OpenAICompatibleClient.parsePromptTiming(from: data), PromptTiming(tokens: 812, milliseconds: 845.5))
        XCTAssertNil(OpenAICompatibleClient.parsePromptTiming(from: Data(#"{"choices":[]}"#.utf8)))
    }

    func testMemoryLastsTwoMinutesAfterListeningStops() {
        let stop = Date(timeIntervalSince1970: 1000)
        var memory = ConversationMemory()
        memory.add(user: "Capital of France?", assistant: "Paris.")
        memory.stoppedListening(at: stop)
        memory.forgetIfStale(at: stop.addingTimeInterval(119))
        XCTAssertEqual(memory.exchanges.count, 1, "A new start within 2 minutes carries on")
        memory.stoppedListening(at: stop.addingTimeInterval(200))
        memory.forgetIfStale(at: stop.addingTimeInterval(200 + ConversationMemory.keepFor + 1))
        XCTAssertTrue(memory.exchanges.isEmpty, "After 2 minutes it starts fresh")

        // "Remember conversation" set to 60 minutes.
        memory.add(user: "Capital of Spain?", assistant: "Madrid.")
        memory.stoppedListening(at: stop)
        memory.forgetIfStale(at: stop.addingTimeInterval(59 * 60), keepFor: 3600)
        XCTAssertEqual(memory.exchanges.count, 1)
        memory.stoppedListening(at: stop)
        memory.forgetIfStale(at: stop.addingTimeInterval(61 * 60), keepFor: 3600)
        XCTAssertTrue(memory.exchanges.isEmpty)
        XCTAssertEqual(ConversationMemory.memoryLabel(minutes: 60), "1 hour")
    }

    func testAQuestionToTheUserListensForTheAnswer() {
        XCTAssertTrue(ConversationEngine.asksUser("Sure. What time is the match?"))
        XCTAssertTrue(ConversationEngine.asksUser("Which Sam do you mean?\n"))
        XCTAssertTrue(ConversationEngine.asksUser("Did you mean \"tomorrow?\""))
        XCTAssertFalse(ConversationEngine.asksUser("Paris is the capital of France."))
        XCTAssertFalse(ConversationEngine.asksUser("Why? Because it rains a lot."))
        XCTAssertFalse(ConversationEngine.asksUser(""))
    }

    func testAnAnswerTurnEndsByItself() {
        var config = ConversationConfig(mode: .pushToTalk, detectEndOfTurn: false, mainPrompt: "", emotionPrompt: "",
                                        timings: .afterPause(seconds: 0), keepListening: false)
        XCTAssertFalse(config.endsTurnsAutomatically)
        config.answeringQuestion = true
        XCTAssertEqual(config.effectiveTimings.longSilence, ConversationConfig.wakeWordSilence)
        XCTAssertTrue(config.endsTurnsAutomatically)
    }
}
