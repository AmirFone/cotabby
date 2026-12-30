import XCTest
@testable import Cotabby

/// The working half of the word language model, run for real through llama.cpp on a model made up
/// for the purpose (`TinyModelFile`), so these need no installed model.
final class WordLanguageModelCoreTests: XCTestCase {
    private let before = LanguageModelContext.Key(text: "She said that", isSpaced: true)
    private let finished = LanguageModelContext.Key(text: "She said that he", isSpaced: true)

    private func makeCore() throws -> WordLanguageModelCore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let model = folder.appendingPathComponent("tiny.gguf")
        try TinyModelFile.write(to: model)
        let list = folder.appendingPathComponent("words.txt")
        let words = "she 90\nsaid 80\nthat 100\nhe 95\nshin 5\nshins 2\nshiny 13\nshine 30\nwalk 40\nwalked 30\nthe 200\n"
        try words.write(to: list, atomically: true, encoding: .utf8)
        let core = try XCTUnwrap(WordLanguageModelCore(modelURL: model, wordListURLs: [list]))
        XCTAssertTrue(core.canRollBack)
        return core
    }

    /// Whether two answers hold the same array, not only equal numbers: one was not built again.
    private func isSameAnswer(_ first: LanguageModelScores, _ second: LanguageModelScores) -> Bool {
        first.logProbabilities.withUnsafeBufferPointer { left in
            second.logProbabilities.withUnsafeBufferPointer { left.baseAddress == $0.baseAddress }
        }
    }

    func test_answerForATextLookedAheadTo_isNotBuiltAgain() throws {
        // #given a model that has read a text and looked ahead to it with the next word finished
        let core = try makeCore()
        XCTAssertNotNil(core.scores(for: before))
        let ahead = try XCTUnwrap(core.lookAhead(to: finished))

        // #when that text is asked for, as the service does to move the model's memory on
        let answer = try XCTUnwrap(core.scores(for: finished))

        // #then the answer is the one already built
        XCTAssertTrue(isSameAnswer(answer, ahead))
    }

    func test_answerNotBuiltAgain_isWhatReadingTheTextAfreshGives() throws {
        // #given the answer taken from the look-ahead, and a second model that reads the text directly
        let core = try makeCore()
        XCTAssertNotNil(core.scores(for: before))
        XCTAssertNotNil(core.lookAhead(to: finished))
        let kept = try XCTUnwrap(core.scores(for: finished))
        let fresh = try XCTUnwrap(try makeCore().scores(for: finished))

        // #then every word has the same number and the words come in the same order
        XCTAssertEqual(kept.key, fresh.key)
        for (left, right) in zip(kept.logProbabilities, fresh.logProbabilities) where left != right {
            XCTAssertEqual(left, right, accuracy: 0.001)
        }
        XCTAssertEqual(kept.best(prefix: "", limit: 10).map(\.word), fresh.best(prefix: "", limit: 10).map(\.word))
        XCTAssertEqual(kept.best(prefix: "sh", limit: 5).map(\.word), fresh.best(prefix: "sh", limit: 5).map(\.word))
    }

    func test_answerNotBuiltAgain_stillMovesTheModelsMemoryToThatText() throws {
        // #given an answer taken from the look-ahead
        let core = try makeCore()
        XCTAssertNotNil(core.scores(for: before))
        XCTAssertNotNil(core.lookAhead(to: finished))
        let answer = try XCTUnwrap(core.scores(for: finished))

        // #then the model holds that text: nothing to look ahead to for it, the next word can be
        // looked ahead to from it, and the exact pass has it to work from
        XCTAssertNil(core.lookAhead(to: finished))
        XCTAssertNotNil(core.lookAhead(to: .init(text: "She said that he walked", isSpaced: true)))
        XCTAssertNotNil(core.refine(answer, forPrefix: "sh"))
    }

    // MARK: - Work that is not done twice

    private func assertSame(_ left: LanguageModelScores, _ right: LanguageModelScores, line: UInt = #line) {
        XCTAssertEqual(left.key, right.key, line: line)
        for (one, other) in zip(left.logProbabilities, right.logProbabilities) where one != other {
            XCTAssertEqual(one, other, accuracy: 0.001, line: line)
        }
    }

    /// Two recorded days had 3,600 passes for an answer that was already on the strip.
    func test_reachingATextReadAhead_runsTheModelNoMore() throws {
        // #given a text read ahead
        let core = try makeCore()
        XCTAssertNotNil(core.scores(for: before))
        XCTAssertNotNil(core.lookAhead(to: finished))
        _ = core.takeWork()

        // #when the writer gets there
        XCTAssertNotNil(core.scores(for: finished))

        // #then nothing was read
        XCTAssertEqual(core.takeWork().decodes, 0)
    }

    func test_fromATextReachedWithoutAPass_theNextAnswersAreAsIfItHadBeenRead() throws {
        // #given one model that got to a text by reading ahead, and one that read it
        let core = try makeCore(), direct = try makeCore()
        XCTAssertNotNil(core.scores(for: before))
        XCTAssertNotNil(core.lookAhead(to: finished))
        let kept = try XCTUnwrap(core.scores(for: finished)), read = try XCTUnwrap(direct.scores(for: finished))

        // #then what both work out from there is the same
        assertSame(try XCTUnwrap(core.refine(kept, forPrefix: "sh")), try XCTUnwrap(direct.refine(read, forPrefix: "sh")))
        let next = LanguageModelContext.Key(text: "She said that he walked", isSpaced: true)
        assertSame(try XCTUnwrap(core.scores(for: next)), try XCTUnwrap(direct.scores(for: next)))
    }

    func test_deletingBackToAnEarlierText_runsTheModelNoMore() throws {
        // #given a text, and the word after it finished
        let core = try makeCore()
        let first = try XCTUnwrap(core.scores(for: before))
        XCTAssertNotNil(core.scores(for: finished))
        _ = core.takeWork()

        // #when the writer deletes that word
        let again = try XCTUnwrap(core.scores(for: before))

        // #then the first answer is given again, nothing was read, and the word can be typed once more
        XCTAssertTrue(isSameAnswer(first, again))
        XCTAssertEqual(core.takeWork().decodes, 0)
        assertSame(try XCTUnwrap(core.scores(for: finished)), try XCTUnwrap(try makeCore().scores(for: finished)))
    }

    func test_theLettersTypedAndTheTextsAhead_areWorkedOutInOnePass_asInOneEach() throws {
        // #given letters worth an exact pass, and two texts the word may end in
        let together = try makeCore(), apart = try makeCore()
        let texts = ["She said that shine", "She said that she"].map { LanguageModelContext.Key(text: $0, isSpaced: true) }
        let answer = try XCTUnwrap(together.scores(for: before)), other = try XCTUnwrap(apart.scores(for: before))
        _ = together.takeWork()

        // #when they are asked for together
        let prepared = together.prepare(refining: (answer, "sh"), ahead: texts)

        // #then the model ran once, and the numbers are those of one pass for each
        XCTAssertEqual(together.takeWork().decodes, 1)
        assertSame(try XCTUnwrap(prepared.refined), try XCTUnwrap(apart.refine(other, forPrefix: "sh")))
        XCTAssertEqual(prepared.ahead.map(\.key), texts)
        for (ahead, text) in zip(prepared.ahead, texts) { assertSame(ahead, try XCTUnwrap(apart.lookAhead(to: text))) }
    }

    func test_aLongText_withTextsReadAheadAtEveryLetter_staysRight() throws {
        // #given a model that reads two texts ahead at each letter of forty words, and goes to one of them,
        // to neither, or back
        let core = try makeCore()
        let words = ["she", "said", "that", "he", "walked", "shine", "the", "shins"]
        var text = "She"
        for index in 0..<40 {
            let word = words[index % words.count]
            XCTAssertNotNil(core.scores(for: .init(text: text, isSpaced: true)))
            for letters in 1...word.count {
                _ = core.prepare(refining: nil, ahead: [
                    .init(text: text + " " + word.prefix(letters), isSpaced: true),
                    .init(text: text + " " + words[(index + letters) % words.count], isSpaced: true)
                ])
            }
            if index % 7 == 3 { XCTAssertNotNil(core.scores(for: .init(text: String(text.dropLast(2)), isSpaced: false))) }
            text += index % 5 == 4 ? " unlisted" : " " + word
        }

        // #then its answer is the one a model gives that reads the text in one go
        let last = LanguageModelContext.Key(text: text, isSpaced: true)
        assertSame(try XCTUnwrap(core.scores(for: last)), try XCTUnwrap(try makeCore().scores(for: last)))
    }

    func test_waking_leavesWhatTheModelHasRead() throws {
        // #given a model on a text
        let core = try makeCore()
        let answer = try XCTUnwrap(core.scores(for: before))
        _ = core.takeWork()

        // #when it is woken
        core.wake()

        // #then it ran, and goes on from that text as before
        XCTAssertEqual(core.takeWork().decodes, 1)
        let other = try makeCore()
        let fresh = try XCTUnwrap(other.scores(for: before))
        assertSame(try XCTUnwrap(core.refine(answer, forPrefix: "sh")), try XCTUnwrap(other.refine(fresh, forPrefix: "sh")))
        assertSame(try XCTUnwrap(core.scores(for: finished)), try XCTUnwrap(other.scores(for: finished)))
    }

    func test_wakingAModelThatHasReadNothing_leavesItReady() throws {
        let core = try makeCore()
        core.wake()
        assertSame(try XCTUnwrap(core.scores(for: before)), try XCTUnwrap(try makeCore().scores(for: before)))
    }
}
