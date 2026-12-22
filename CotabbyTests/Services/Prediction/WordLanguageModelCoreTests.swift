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
}
