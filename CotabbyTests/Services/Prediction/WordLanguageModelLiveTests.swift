import XCTest
@testable import Cotabby

/// The word language model service with a real model file: load, answer, refine, and keep up with
/// requests that arrive faster than it answers. Needs no screen or typing, so it can run where the
/// live typing test cannot. Runs only with TEST_RUNNER_WORD_LM_FILE set to a GGUF the app can use.
/// The dictionary is the one in the app bundle the tests run inside.
@MainActor
final class WordLanguageModelLiveTests: XCTestCase {
    private func makeService(myWords: MyWords? = nil, recentWriting: RecentWriting? = nil) throws -> WordLanguageModelService {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["WORD_LM_FILE"] else {
            throw XCTSkip("Set TEST_RUNNER_WORD_LM_FILE to run against a real model")
        }
        let wordLists = WordLanguageModelService.bundledWordListURLs()
        XCTAssertEqual(wordLists.count, 3, "the dictionary, the supplement and the software terms should all be in the bundle")
        return WordLanguageModelService(
            modelURL: URL(fileURLWithPath: model), wordListURLs: wordLists, recentWriting: recentWriting, myWords: myWords
        )
    }

    func test_myWords_areReadFirst_andMakeTheirWordsLikelier() throws {
        // #given the writer's list with one word on it, and a service without it
        let suiteName = "cotabby.test.live.mywords.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let words = MyWords(defaults: defaults)
        words.add("rhythm")
        let withList = try makeService(myWords: words)
        let without = try makeService()
        let text = "The band kept a steady "

        // #when both answer for the same text
        let named = try XCTUnwrap(answer(withList, for: text))
        let plain = try XCTUnwrap(answer(without, for: text))

        // #then the list starts what the model read, and its word came out likelier for it
        XCTAssertTrue(named.key.text.hasPrefix("My words: rhythm.\n"))
        XCTAssertFalse(plain.key.text.hasPrefix("My words"))
        let likelier = try XCTUnwrap(named.logProbability(of: "rhythm"))
        let usual = try XCTUnwrap(plain.logProbability(of: "rhythm"))
        XCTAssertGreaterThan(likelier, usual)
    }

    func test_afterASmileyOrABacktick_noRareNamesLeadTheAnswer() throws {
        // #given text after which the model expects a sign and not a word
        let service = try makeService()
        for text in ["We tell them because it works :D ", "and then we:) ", "See you there :) ", "Look at (the first one) ", "It was fine and r"] {
            // #when it is asked for the next word
            let scores = try XCTUnwrap(answer(service, for: text))
            let prefix = text.hasSuffix(" r") ? "r" : ""
            let best = scores.best(prefix: prefix, limit: 5).map(\.word)

            // #then the strip is not filled with names that only share a bare space
            let names: Set = ["raphael", "ives", "ellington", "iva", "iberia"]
            XCTAssertTrue(names.isDisjoint(with: best), "\(text): \(best)")
        }
    }

    func test_likelihoodsInHand_tellTheWordTheSentenceMeans_andNeverRunTheModel() throws {
        // #given the answer for a sentence, worked out for the strip before the slip was begun
        let service = try makeService()
        let text = "Can you see when the last row was added to that "
        XCTAssertNil(service.likelihoodsInHand(of: ["table"], afterText: text), "nothing was worked out yet")
        _ = try XCTUnwrap(answer(service, for: text))

        // #when a slip typed there is judged (`tvble`), with two words no list has
        let words = ["table", "title", "tubule", "qqzzy"]
        let likelihoods = try XCTUnwrap(service.likelihoodsInHand(of: words, afterText: text))

        // #then the sentence leaves room for one of them only
        XCTAssertNil(likelihoods[3])
        let share = AutoFixInContext.shareOfTheFirst(scores: [1.8, 0.9, 0.8, 0.5], likelihoods: likelihoods)
        XCTAssertGreaterThanOrEqual(share, AutoFixInContext.leastShare)
        XCTAssertNil(service.likelihoodsInHand(of: words, afterText: "Some other text "), "not asked, not known")
    }

    /// Asks until the service has an answer for `text`, the way the strip does: ask, get nil, be
    /// called back, ask again.
    private func answer(_ service: WordLanguageModelService, for text: String, timeout: TimeInterval = 30) -> LanguageModelScores? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let scores = service.scores(forTextBefore: text) { return scores }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return nil
    }

    /// Keeps asking for `text`, as the strip does on every draw, until the service has nothing
    /// more on its way for it: the answer, and the exact pass for the letters typed, which the
    /// strip also waits for. False when that takes longer than a writer would notice many times
    /// over.
    private func settles(_ service: WordLanguageModelService, for text: String, timeout: TimeInterval = 2) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            _ = service.scores(forTextBefore: text)
            if !service.isAnswerPending(forTextBefore: text) { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return false
    }

    /// Keeps asking for `text` (a word in progress), as the strip does on every key, until the
    /// service has worked out the answer for the text with that word finished: `finished` when
    /// given, otherwise whichever word the service chose to look ahead to.
    private func waitForLookAhead(
        _ service: WordLanguageModelService, typing text: String, finished: String? = nil, timeout: TimeInterval = 20
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            _ = service.scores(forTextBefore: text)
            if let ready = service.lookAheadText, finished == nil || ready == finished { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return false
    }

    /// Look-ahead needs a model that can take pieces back out of its memory; with one that cannot
    /// (Qwen 3.5) the feature is off and its tests have nothing to check.
    private func skipUnlessTheModelCanLookAhead() throws {
        guard let path = ProcessInfo.processInfo.environment["WORD_LM_FILE"] else {
            throw XCTSkip("Set TEST_RUNNER_WORD_LM_FILE to run against a real model")
        }
        let core = try XCTUnwrap(WordLanguageModelCore(
            modelURL: URL(fileURLWithPath: path), wordListURLs: WordLanguageModelService.bundledWordListURLs()
        ))
        try XCTSkipUnless(core.canRollBack, "this model cannot wind its memory back, so it has no look-ahead")
    }

    func test_pastTenseContext_putsThePastFormFirst() throws {
        // #given a real model and a sentence set in the past
        let service = try makeService()

        // #when the strip asks with the letters `walk` typed
        let scores = answer(service, for: "Yesterday we walk")

        // #then the past form is the likeliest of the forms that start with those letters
        XCTAssertEqual(scores?.best(prefix: "walk", limit: 1).first?.word, "walked")
    }

    func test_answerIsReadyCallback_firesAndNothingStaysPending() throws {
        // #given a service that has not loaded its model yet
        let service = try makeService()
        var callbacks = 0
        service.onReady = { callbacks += 1 }

        // #when an answer is asked for and waited on
        XCTAssertNil(service.scores(forTextBefore: "She is still walk"))
        let scores = answer(service, for: "She is still walk")

        // #then the callback fired, the answer is there, and the strip has nothing left to wait for
        XCTAssertNotNil(scores)
        XCTAssertGreaterThan(callbacks, 0)
        XCTAssertTrue(settles(service, for: "She is still walk"))
    }

    func test_requestsFasterThanAnswers_endOnTheNewestText() throws {
        // #given a service with its model loaded
        let service = try makeService()
        XCTAssertNotNil(answer(service, for: "I would like "))

        // #when a writer types three words faster than the model answers, with letters in between
        // (each of which asks for a refinement of the answer it has)
        for text in ["I would like t", "I would like to ", "I would like to g", "I would like to go ", "I would like to go h"] {
            _ = service.scores(forTextBefore: text)
        }

        // #then the answer for the newest text arrives; a refinement never took its place
        let newest = answer(service, for: "I would like to go h", timeout: 10)
        XCTAssertEqual(newest?.key.text, "I would like to go")
        XCTAssertTrue(settles(service, for: "I would like to go h"))
    }

    func test_exactPassInOnePass_ordersTheWordsAsOnePieceAtATimeDoes() throws {
        // #given the same model twice: one reads the pieces of an exact pass together, one in turn
        guard let path = ProcessInfo.processInfo.environment["WORD_LM_FILE"] else {
            throw XCTSkip("Set TEST_RUNNER_WORD_LM_FILE to run against a real model")
        }
        let lists = WordLanguageModelService.bundledWordListURLs()
        let together = try XCTUnwrap(WordLanguageModelCore(modelURL: URL(fileURLWithPath: path), wordListURLs: lists))
        let inTurn = try XCTUnwrap(WordLanguageModelCore(
            modelURL: URL(fileURLWithPath: path), wordListURLs: lists, readsPiecesInOnePass: false
        ))
        try XCTSkipUnless(together.canBranch && inTurn.canRollBack, "this model cannot do both")
        XCTAssertFalse(inTurn.canBranch)

        for (text, prefix) in [("After the long run my ", "sh"), ("We should ", "re"), ("I would like to ", "th"), ("She said that ", "c")] {
            // #when both refine the same answer for the same letters
            let key = try XCTUnwrap(LanguageModelContext.make(textBefore: text)).key
            let first = try XCTUnwrap(together.scores(for: key))
            let second = try XCTUnwrap(inTurn.scores(for: key))
            // Each keeps going until nothing is left worth a pass, as the strip does: in turn
            // takes three pieces a round, together takes all of them.
            func settled(_ core: WordLanguageModelCore, from start: LanguageModelScores) -> LanguageModelScores {
                var scores = start
                for _ in 0..<8 {
                    guard let next = core.refine(scores, forPrefix: prefix) else { break }
                    scores = next
                }
                return scores
            }
            let one = settled(together, from: first)
            let other = settled(inTurn, from: second)

            // #then the words come out in the same order with the same numbers
            let fromOne = one.best(prefix: prefix, limit: 5)
            let fromOther = other.best(prefix: prefix, limit: 5)
            XCTAssertEqual(fromOne.map(\.word), fromOther.map(\.word), "after '\(text)\(prefix)'")
            for (left, right) in zip(fromOne, fromOther) {
                XCTAssertEqual(left.logProbability, right.logProbability, accuracy: 0.05, "\(left.word) after '\(text)\(prefix)'")
            }
            // #then the text is still in the model's memory: the next exact pass has it to branch from
            XCTAssertNotNil(together.scores(for: key))
        }
    }

    func test_exactPass_changesTheNumbersInHandWithoutCallingAnyoneBack() throws {
        // #given an answer for a word in progress, whose letters single out words worth a pass
        let service = try makeService()
        let text = "After the long run my shin"
        guard let first = answer(service, for: text) else { return XCTFail("no answer") }
        try XCTSkipIf(first.piecesWorthRefining(prefix: "shin").isEmpty, "nothing to refine for these letters")
        var callbacks = 0
        service.onReady = { callbacks += 1 }

        // #when the exact pass (asked for by the call that returned the answer) has had time to
        // run. Nothing is asked in the meantime: every question could start another pass.
        XCTAssertFalse(service.isAnswerPending(forTextBefore: text), "the strip must not wait for the exact pass")
        RunLoop.main.run(until: Date().addingTimeInterval(1))

        // #then no redraw was asked for, and the next question gets the exact numbers
        XCTAssertEqual(callbacks, 0)
        XCTAssertFalse(try XCTUnwrap(service.scores(forTextBefore: text)).refinedPieces.isEmpty)
    }

    func test_typicalPass_isKnownAfterAFewAnswers_andSetsTheWait() throws {
        let service = try makeService()
        XCTAssertNil(service.typicalPassMilliseconds)
        XCTAssertEqual(service.waitLimit, LanguageModelWait.shortest)

        for text in ["I would like ", "I would like to ", "I would like to go ", "I would like to go home "] {
            XCTAssertNotNil(answer(service, for: text))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let typical = try XCTUnwrap(service.typicalPassMilliseconds)
        XCTAssertLessThan(typical, 2_000, "the pass that loaded the model must not be the typical one")
        XCTAssertEqual(service.waitLimit, LanguageModelWait.limit(typicalPassMilliseconds: typical))
    }

    func test_refinement_leavesTheServiceAnsweringWhateverTheModelCanDo() throws {
        // #given an answer, and letters that single out words sharing a first piece
        let service = try makeService()
        let text = "After the long run my shin"
        guard let first = answer(service, for: text) else { return XCTFail("no answer") }

        // #when the strip keeps asking for the same text, as it does after every redraw, until
        // nothing is left to refine or the model has declined (some cannot take a piece back out of
        // their memory, and are not asked again)
        let deadline = Date().addingTimeInterval(3)
        var latest = first
        while Date() < deadline, !latest.piecesWorthRefining(prefix: "shin").isEmpty {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            latest = service.scores(forTextBefore: text) ?? latest
        }

        // #then the answer is still there for the same text, and the next word is answered too:
        // a refused rollback empties the model's memory, and the next answer must read the text afresh
        XCTAssertEqual(service.scores(forTextBefore: text)?.key, first.key)
        XCTAssertNotNil(answer(service, for: "After the long run my shins were ", timeout: 10))
    }

    func test_lookAhead_hasTheNextWordsAnswerReadyAtTheSpace() throws {
        // #given a writer who has typed a whole word, and a moment for the model to look ahead
        try skipUnlessTheModelCanLookAhead()
        let service = try makeService()
        XCTAssertNotNil(answer(service, for: "Yesterday we walked"))
        XCTAssertTrue(waitForLookAhead(service, typing: "Yesterday we walked", finished: "Yesterday we walked"))

        // #when the space is pressed
        let atOnce = service.scores(forTextBefore: "Yesterday we walked ")

        // #then the next word's answer is there on the first ask, with nothing to wait for
        XCTAssertEqual(atOnce?.key.text, "Yesterday we walked")
        XCTAssertFalse(service.isAnswerPending(forTextBefore: "Yesterday we walked "))
    }

    func test_aConversation_hasTheFirstStripOfEveryMessageReady() throws {
        // #given a chat box that is empty again after each message, read while the caret rests in it
        let recent = RecentWriting(), service = try makeService(recentWriting: recent)
        let messages = [
            "the build is green again after the last change", "can you look at the page for the new team",
            "I will send the numbers before the meeting", "we should move the date to next week",
            "the second test still fails on my machine", "thanks for the quick look at this"
        ]
        XCTAssertNotNil(answer(service, for: "The first message "))
        for message in messages {
            service.getReady(forTextBefore: "")
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))

            // #when the message just sent joins what the model reads, and the next one is begun a second later
            recent.add(message)
            RunLoop.main.run(until: Date().addingTimeInterval(1))

            // #then the first letter waits for nothing
            XCTAssertNotNil(service.scores(forTextBefore: "t"), "after: \(message)")
        }
    }

    func test_lookAhead_givesTheSameWordsAsReadingTheTextDirectly() throws {
        // #given the answer a fresh service reads directly
        try skipUnlessTheModelCanLookAhead()
        let directService = try makeService()
        let direct = try XCTUnwrap(answer(directService, for: "She said that he "))

        // #when another service reaches the same text by looking ahead from the word before
        let service = try makeService()
        XCTAssertNotNil(answer(service, for: "She said that he"))
        XCTAssertTrue(waitForLookAhead(service, typing: "She said that he", finished: "She said that he"))
        let ahead = try XCTUnwrap(service.scores(forTextBefore: "She said that he "))

        // #then both offer the same words in the same order
        XCTAssertEqual(ahead.best(prefix: "", limit: 5).map(\.word), direct.best(prefix: "", limit: 5).map(\.word))
    }

    func test_lookAhead_leavesTheCurrentWordsRefinementsWorking() throws {
        // #given a word in progress whose look-ahead has run (to whichever word the strip led with)
        try skipUnlessTheModelCanLookAhead()
        let service = try makeService()
        XCTAssertNotNil(answer(service, for: "After the long run my s"))
        XCTAssertTrue(waitForLookAhead(service, typing: "After the long run my s"))

        // #when more letters single out words sharing a first piece, and the strip keeps asking
        let text = "After the long run my shin"
        let deadline = Date().addingTimeInterval(3)
        var latest = try XCTUnwrap(service.scores(forTextBefore: text))
        let refinedBefore = latest.refinedPieces
        while Date() < deadline, latest.refinedPieces == refinedBefore {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            latest = service.scores(forTextBefore: text) ?? latest
        }

        // #then the exact pass still happened: the look-ahead put the model's memory back
        XCTAssertGreaterThan(latest.refinedPieces.count, refinedBefore.count)
    }

    /// A real model keeps its memory in more than one part (Gemma has a sliding window beside the whole
    /// text), which the made-up one of `WordLanguageModelCoreTests` does not.
    func test_goingOnToTextsReadAhead_forAWholeParagraph_givesWhatReadingItAfreshGives() throws {
        // #given a model that gets through a paragraph on texts read ahead alone, passing and refining as it goes
        guard let path = ProcessInfo.processInfo.environment["WORD_LM_FILE"] else {
            throw XCTSkip("Set TEST_RUNNER_WORD_LM_FILE to run against a real model")
        }
        func makeCore() throws -> WordLanguageModelCore {
            try XCTUnwrap(WordLanguageModelCore(
                modelURL: URL(fileURLWithPath: path), wordListURLs: WordLanguageModelService.bundledWordListURLs()
            ))
        }
        let core = try makeCore()
        try XCTSkipUnless(core.canRollBack && core.canBranch, "this model has no look-ahead")
        let paragraph = "We moved the import to the new server last week and it has been quicker since then. The report is still late on "
            + "some days because two of the tables are filled by hand and nobody was told that they had to be ready before noon"
        let words = paragraph.split(separator: " ").map(String.init)
        var text = words[0]
        XCTAssertNotNil(core.scores(for: .init(text: text, isSpaced: true)))
        var worst: Float = 0, passes = 0
        for (index, word) in words.dropFirst().enumerated() {
            let here = try XCTUnwrap(core.scores(for: .init(text: text, isSpaced: true)))
            let other = LanguageModelContext.Key(text: text + " something", isSpaced: true)
            let next = LanguageModelContext.Key(text: text + " " + word, isSpaced: true)
            _ = core.prepare(refining: (here, String(word.lowercased().prefix(2))), ahead: [other, next])
            _ = core.takeWork()

            // #when the writer finishes the word
            let kept = try XCTUnwrap(core.scores(for: next))
            passes += core.takeWork().decodes
            text = next.text

            // #then now and then a model that reads the text in one go is asked the same
            guard index % 9 == 8 else { continue }
            let read = try XCTUnwrap(try makeCore().scores(for: next))
            XCTAssertEqual(kept.best(prefix: "", limit: 3).map(\.word), read.best(prefix: "", limit: 3).map(\.word), text)
            for item in read.best(prefix: "", limit: 20) {
                worst = max(worst, abs(item.logProbability - (kept.logProbability(of: item.word) ?? -99)))
            }
        }
        XCTAssertEqual(passes, 0)
        // Reading a piece at a time and all at once differ a little on the GPU, as they always have.
        print("SPEED paragraph read ahead, largest difference among the twenty best words: \(worst)")
        XCTAssertLessThan(worst, 0.6)
    }
}
