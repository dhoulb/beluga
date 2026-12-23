import XCTest
@testable import VoiceAssistantLibrary

// MARK: - Reaction emoji

final class ReactionEmojiTests: XCTestCase {
    func testAcceptsAnySingleEmoji() {
        for emoji in ["🐶", "🚀", "❤️", "👂", "😭", "🫠", "👍🏽", "🏳️‍🌈"] {
            XCTAssertEqual(PauseWords.sanitizeEmoji(emoji), emoji, "\(emoji) should be accepted")
        }
    }

    func testRejectsTextDigitsAndMultipleEmojis() {
        for value in ["", "ok", "1", "#", "👍👍", "👍 nice"] {
            XCTAssertEqual(PauseWords.sanitizeEmoji(value), PauseWords.fallbackEmoji, "\(value) should be rejected")
        }
    }

    func testEmojiAreSplitFromSpokenWords() {
        let split = PauseWords.splitEmoji("Boil it for seven minutes. 🥚")
        XCTAssertEqual(split.text, "Boil it for seven minutes.")
        XCTAssertEqual(split.emoji, ["🥚"])
        XCTAssertEqual(PauseWords.splitEmoji("Take 2 #1 picks").emoji, [])
        XCTAssertEqual(PauseWords.splitEmoji("🎉").text, "")
        XCTAssertTrue(PauseWords.isSilent(PauseWords.splitEmoji("… 🥚").text))
        XCTAssertFalse(PauseWords.isSilent("OK."))
    }

    func testThinkingFaceBecomesThoughtBubble() {
        XCTAssertEqual(PauseWords.sanitizeEmoji("🤔"), "💭")
    }
}

// MARK: - Pause check

final class PauseCheckTests: XCTestCase {
    func testWaitLineAndAnswer() {
        XCTAssertNil(AnswerDraft.start(of: "", finished: false))
        XCTAssertNil(AnswerDraft.start(of: " …", finished: false), "Not sure until the line ends")
        XCTAssertEqual(AnswerDraft.start(of: "… 👀\n", finished: false), .wait(emoji: "👀"))
        XCTAssertEqual(AnswerDraft.start(of: "...🔥", finished: true), .wait(emoji: "🔥"))
        XCTAssertEqual(AnswerDraft.start(of: "…", finished: true), .wait(emoji: ""))
        XCTAssertEqual(AnswerDraft.start(of: "P", finished: false), .answer)
        XCTAssertEqual(AnswerDraft.start(of: "", finished: true), .wait(emoji: ""))
    }

    func testJSONWaitAndAnswer() {
        XCTAssertNil(AnswerDraft.start(of: #"{"kind":"wa"#, finished: false))
        XCTAssertNil(AnswerDraft.start(of: #"{"kind":"wait","say":""#, finished: false), "Not sure until the emoji ends")
        XCTAssertEqual(AnswerDraft.start(of: #"{"kind":"wait","say":"👀"}"#, finished: false), .wait(emoji: "👀"))
        XCTAssertEqual(AnswerDraft.start(of: #"{"kind":"ignore","say":"👀"}"#, finished: false), .wait(emoji: "👀"), "Said to someone else: the turn goes on")
        XCTAssertEqual(AnswerDraft.start(of: #"{"kind":"act""#, finished: false), .answer, "As soon as the kind is known")
        XCTAssertEqual(AnswerDraft.start(of: #"{"say":""#, finished: false), .answer, "A reply with no kind (Ollama)")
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

    func testAutomaticPauses() {
        XCTAssertNil(PauseTimings.automatic.longSilence, "Only the Brain ends a turn on a pause")
        XCTAssertEqual((0..<8).map { PauseTimings.checkTimes(after: $0) }, [0.4, 2, 5, 10, 20, 40, 100, 160], "Backs off, then every minute, no end")
        XCTAssertEqual(PauseTimings.tag(seconds: 0.4), "<pause 0.4s>")
        XCTAssertEqual(PauseTimings.tag(seconds: 20), "<pause 20s>")
        XCTAssertEqual(ConversationMemory.memoryLabel(minutes: 0), "Off")
        XCTAssertEqual(ConversationMemory.memoryChoices.prefix(2), [0, 1])
    }

    func testNoLongSilenceWhenPausesAreOff() {
        let detector = PauseDetector(threshold: 0.1, timings: .automatic)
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
    func testOnlyAPauseSaysHowToWait() {
        XCTAssertFalse(SystemPrompts.brain(SystemPrompts.main).contains("<pause"))
        XCTAssertTrue(PauseTimings.note(seconds: 0.4).hasPrefix("<pause 0.4s>\n(Code: silent for 0.4s. Cut off"))
        XCTAssertTrue(PauseTimings.note(seconds: 5).hasSuffix("as usual.)"))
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

    /// A reply whose tools did not finish goes into the messages with
    /// nothing said, as in the prompt's examples.
    func testMessagesForAStoppedReply() {
        XCTAssertEqual(ConversationEngine.withoutSay(#"{"kind":"act","do":[{"t":"put","w":"a,\"say\":\"b","to":"box"}],"say":"✍️"}"#),
                       #"{"kind":"act","do":[{"t":"put","w":"a,\"say\":\"b","to":"box"}],"say":""}"#)
        XCTAssertEqual(ConversationEngine.answerJSON(#"No "Bob" here."#), #"{"kind":"answer","say":"No \"Bob\" here."}"#)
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
    private func exchange(_ words: String, _ spoken: String) -> ConversationMemory.Exchange {
        .init(words: words, spoken: spoken, messages: [["role": "user", "content": words], ["role": "assistant", "content": spoken]])
    }

    func testLongNotesFromCodeAreCutInTheHistory() {
        var memory = ConversationMemory()
        let page = ToolPrompts.code("page: " + String(repeating: "word ", count: 500))
        memory.add(.init(words: "Sum up this page", spoken: "Words.", messages: [
            ["role": "user", "content": "Sum up this page"], ["role": "assistant", "content": "{}"],
            ["role": "user", "content": page], ["role": "assistant", "content": "Words."]
        ]))
        XCTAssertLessThan(memory.messages[2]["content"]?.count ?? 0, 610)
        XCTAssertEqual(memory.messages.count, 4)
    }

    func testMemoryTrimsByTokensInBlocks() {
        var memory = ConversationMemory()
        // About 30 tokens an exchange: 1 ms a token allows 4,000, then cuts to 2,000.
        let long = String(repeating: "word ", count: 10)
        var trims = 0
        for index in 1...200 where memory.add(exchange("Q\(index) " + long, "A\(index) " + long), msPerToken: 1) {
            trims += 1
            XCTAssertLessThanOrEqual(memory.tokenCount, 2000)
            XCTAssertGreaterThan(memory.tokenCount, 1900)
        }
        XCTAssertGreaterThan(trims, 0)
        XCTAssertLessThan(trims, 10, "The cache breaks once in a while, not every turn")
        XCTAssertTrue(memory.exchanges.last?.words.hasPrefix("Q200") ?? false)
        XCTAssertEqual(memory.messages.count, memory.exchanges.count * 2)
    }

    func testTrimSizeFollowsTheMacsSpeed() {
        XCTAssertEqual(ConversationMemory.limits(msPerToken: 1).trimTo, 2000)
        XCTAssertEqual(ConversationMemory.limits(msPerToken: 1).limit, 4000)
        XCTAssertEqual(ConversationMemory.limits(msPerToken: 4).trimTo, 500, "A slow Mac trims sooner")
        XCTAssertEqual(ConversationMemory.limits(msPerToken: 0.1).trimTo, 4000, "A fast Mac still has a cap")
        // A long exchange alone is kept: the newest exchange is never dropped.
        var memory = ConversationMemory()
        XCTAssertTrue(memory.add(exchange(String(repeating: "x", count: 30_000), "OK"), msPerToken: 1))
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
        memory.add(exchange("Capital of France?", "Paris."))
        memory.stoppedListening(at: stop)
        memory.forgetIfStale(at: stop.addingTimeInterval(119))
        XCTAssertEqual(memory.exchanges.count, 1, "A new start within 2 minutes carries on")
        memory.stoppedListening(at: stop.addingTimeInterval(200))
        memory.forgetIfStale(at: stop.addingTimeInterval(200 + ConversationMemory.keepFor + 1))
        XCTAssertTrue(memory.exchanges.isEmpty, "After 2 minutes it starts fresh")

        // "Remember conversation" set to 60 minutes.
        memory.add(exchange("Capital of Spain?", "Madrid."))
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
        XCTAssertTrue(ConversationEngine.asksUser("When? ⏰"), "Emoji are shown, not spoken")
        XCTAssertFalse(ConversationEngine.asksUser("Paris is the capital of France."))
        XCTAssertFalse(ConversationEngine.asksUser("Why? Because it rains a lot."))
        XCTAssertFalse(ConversationEngine.asksUser(""))
    }

    func testAnAnswerTurnEndsByItself() {
        var config = ConversationConfig(mode: .pushToTalk, detectEndOfTurn: false, mainPrompt: "",
                                        timings: .automatic, keepListening: false)
        XCTAssertFalse(config.endsTurnsAutomatically)
        config.answeringQuestion = true
        XCTAssertTrue(config.checksPauses, "The Brain decides when the answer is complete")
        XCTAssertTrue(config.endsTurnsAutomatically)
    }
}
