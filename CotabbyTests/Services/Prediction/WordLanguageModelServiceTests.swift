import XCTest
@testable import Cotabby

/// Which installed model the word language model uses.
@MainActor
final class WordLanguageModelServiceTests: XCTestCase {
    private let gemma = "gemma-4-E2B.i1-Q6_K.gguf"
    private let qwen = "Qwen3.5-0.8B-Base.i1-Q6_K.gguf"

    func test_bestCandidate_isTheStrongestInstalledModelThatFits() {
        // #given a Mac with plenty of memory and both models installed
        let best = WordLanguageModelService.bestCandidate(memoryBytes: 64 << 30) { _ in true }

        // #then the stronger one is used
        XCTAssertEqual(best?.fileName, gemma)
    }

    func test_bestCandidate_onASmallMac_skipsTheLargeModel() {
        // #given 8 GB of memory, where a 3.8 GB model would crowd out the writer's apps
        let best = WordLanguageModelService.bestCandidate(memoryBytes: 8 << 30) { _ in true }

        // #then the small base model is used
        XCTAssertEqual(best?.fileName, qwen)
    }

    func test_bestCandidate_onAMidSizedMac_usesTheMidSizedModel() {
        // #given 12 GB of memory: too little for the 3.8 GB model, enough for the 1.3 GB one
        let best = WordLanguageModelService.bestCandidate(memoryBytes: 12 << 30) { _ in true }

        XCTAssertEqual(best?.fileName, "Qwen3.5-2B-Base.i1-Q4_K_M.gguf")
    }

    func test_bestCandidate_usesWhatIsInstalled() {
        let onlyQwen = WordLanguageModelService.bestCandidate(memoryBytes: 64 << 30) { $0 == self.qwen }
        let nothing = WordLanguageModelService.bestCandidate(memoryBytes: 64 << 30) { _ in false }

        XCTAssertEqual(onlyQwen?.fileName, qwen)
        XCTAssertNil(nothing)
    }

    func test_serviceWithNoModel_answersNothingAndNeverCallsBack() {
        // #given no model file at all
        let service = WordLanguageModelService(modelURL: nil, wordListURLs: [])
        var calls = 0
        service.onReady = { calls += 1 }

        // #when the strip asks
        let answer = service.scores(forTextBefore: "I want to ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        // #then there is no answer, no redraw, and nothing for the strip to wait for
        XCTAssertNil(answer)
        XCTAssertEqual(calls, 0)
        XCTAssertFalse(service.isAnswerPending(forTextBefore: "I want to "))
    }

    func test_modelThatFailedToLoad_isLoadedAgainOnALaterRequest() {
        // #given a model whose load fails (the Mac was short of memory at launch)
        let loads = LoadCounter()
        let service = WordLanguageModelService(
            modelURL: URL(fileURLWithPath: "/nonexistent/model.gguf"), wordListURLs: [URL(fileURLWithPath: "/nonexistent/words.txt")],
            loadCore: { _, _ in loads.increment(); return nil }, retryLoadAfter: 0.05
        )
        _ = service.scores(forTextBefore: "I want to ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(loads.value, 1)

        // #when the writer types on after the retry time has passed
        _ = service.scores(forTextBefore: "I want to go ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // #then the load is tried again
        XCTAssertEqual(loads.value, 2)
    }

    func test_modelThatFailedToLoad_isNotLoadedAgainOnEveryKey() {
        // #given a failed load and a long time before the next try
        let loads = LoadCounter()
        let service = WordLanguageModelService(
            modelURL: URL(fileURLWithPath: "/nonexistent/model.gguf"), wordListURLs: [URL(fileURLWithPath: "/nonexistent/words.txt")],
            loadCore: { _, _ in loads.increment(); return nil }, retryLoadAfter: 30
        )

        // #when several words are asked for
        for text in ["I want ", "I want to ", "I want to go "] {
            _ = service.scores(forTextBefore: text)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        // #then the load was tried once
        XCTAssertEqual(loads.value, 1)
    }

    func test_wordLists_areReadInOrderAndAWordListedTwiceTakesItsLargerCount() throws {
        // #given a dictionary and a supplement that repeats two of its words, one with a larger count
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let dictionary = folder.appendingPathComponent("dictionary.txt")
        let supplement = folder.appendingPathComponent("supplement.txt")
        try "the 900\nneighbour 40\nthat's 3\n".write(to: dictionary, atomically: true, encoding: .utf8)
        try "neighbor 30\nthe 5\nthat's 250\nnot a line\n".write(to: supplement, atomically: true, encoding: .utf8)

        // #when both are read, with a file that does not exist between them
        let entries = WordLanguageModelCore.entries(in: [dictionary, folder.appendingPathComponent("missing.txt"), supplement])

        // #then the supplement adds its new word and corrects the count the dictionary understated
        XCTAssertEqual(entries.map(\.word), ["the", "neighbour", "that's", "neighbor"])
        XCTAssertEqual(entries.map(\.count), [900, 40, 250, 30])
    }

    func test_bundledSupplement_hasEverydayWordsTheDictionaryLacks() throws {
        // #given the lists in the app bundle: the dictionary, the everyday words it lacks, and the
        // software-engineering terms
        let urls = WordLanguageModelService.bundledWordListURLs()
        XCTAssertEqual(
            urls.map { $0.deletingPathExtension().lastPathComponent },
            ["frequency_dictionary_en_82_765", "prediction_words_en", TechnicalVocabulary.stripListName]
        )
        let dictionary = Set(WordLanguageModelCore.entries(in: [urls[0]]).map(\.word))
        let everyday = Set(WordLanguageModelCore.entries(in: [urls[1]]).map(\.word))
        let supplement = WordPredictionController.supplementWords()

        // #then the supplement holds the American and current words, and repeats only the
        // dictionary's contractions (to give them their real counts)
        for word in ["neighbor", "favorite", "traveling", "mom", "you've", "dataset"] {
            XCTAssertTrue(supplement.contains(word), word)
        }
        XCTAssertTrue(supplement.contains("that's"))
        XCTAssertTrue(everyday.intersection(dictionary).allSatisfy { $0.contains("'") })
        // #and the terms are known to the strip too, so two in a row do not read as another language
        XCTAssertTrue(supplement.isSuperset(of: ["kubectl", "backend", "jsonb"]))
    }

    private func lookAheadKey(_ text: String, _ probabilities: [String: Float]) -> LanguageModelContext.Key? {
        let scores = LanguageModelFixture.scores(textBefore: text, probabilities)
        guard let context = LanguageModelContext.make(textBefore: text) else { return nil }
        return WordLanguageModelService.lookAheadKey(textBefore: text, context: context, scores: scores)
    }

    func test_lookAheadKey_forAWordTypedInFull_isTheTextWithThatWord() {
        // #given letters that already spell a word, though a longer word is likelier
        let key = lookAheadKey("Yesterday we walk", ["walk": 0.1, "walked": 0.8])

        // #then the look-ahead is for the word as typed: the space may come next
        XCTAssertEqual(key, .init(text: "Yesterday we walk", isSpaced: true))
    }

    func test_lookAheadKey_forLettersThatAreNotAWord_isTheTextWithTheStripsFirstWord() {
        // #given letters that spell no word yet, capitalized by the writer
        let key = lookAheadKey("Yesterday we went. Wal", ["walk": 0.1, "walked": 0.8])

        // #then the look-ahead is for what a pick would type, keeping the writer's letters
        XCTAssertEqual(key, .init(text: "Yesterday we went. Walked", isSpaced: true))
    }

    func test_lookAheadKey_withTheWordList_isTheKeyTheStripAsksForAtTheSpace() throws {
        // #given the writer's word list and a word typed in full in a long field (the start is cut)
        let preface = MyWords.line(for: ["rhythm"])
        let field = String(repeating: "We kept going all week. ", count: 90) + "Yesterday we walk"
        let scores = LanguageModelFixture.scores(textBefore: field, ["walk": 0.1, "walked": 0.8])
        let context = try XCTUnwrap(LanguageModelContext.make(textBefore: field, preface: preface))

        // #when the look-ahead key is made, and the key the strip asks for once the space is typed
        let ahead = WordLanguageModelService.lookAheadKey(textBefore: field, context: context, scores: scores, preface: preface)
        let atSpace = LanguageModelContext.make(textBefore: field + " ", preface: preface)?.key

        // #then they are the same, so the answer worked out ahead is the one used
        XCTAssertEqual(ahead, atSpace)
        XCTAssertTrue(ahead?.text.hasPrefix(preface) ?? false)
    }

    func test_lookAheadKey_isTheTextWithTheLettersReplacedByTheWord_whateverTheTextHolds() throws {
        // #given long, accented and emoji texts, with letters typed at the end
        let openings = [
            "We went. ", String(repeating: "Zoe\u{301} didn\u{2019}t go \u{2014} \u{1F642} fine. ", count: 120),
            "line one\r\nand ", "a \u{1F1FA}\u{1F1F8} "
        ]
        for opening in openings {
            for typed in ["wal", "Wal", "walk", "w"] {
                let text = opening + typed
                let scores = LanguageModelFixture.scores(textBefore: text, ["walk": 0.1, "walked": 0.8])
                let context = try XCTUnwrap(LanguageModelContext.make(textBefore: text))
                let word = typed.lowercased() == "walk" ? typed : typed + "walked".dropFirst(typed.count)

                // #then the key is the one for the text with the word finished and its space
                XCTAssertEqual(
                    WordLanguageModelService.lookAheadKey(textBefore: text, context: context, scores: scores),
                    LanguageModelContext.make(textBefore: opening + word + " ")?.key, text
                )
            }
        }
    }

    func test_lookAheadKey_beforeAnyLetterOrWithNoWordToFinish_isNothing() {
        XCTAssertNil(lookAheadKey("Yesterday we ", ["walk": 0.1]))
        XCTAssertNil(lookAheadKey("Yesterday we zz", ["walk": 0.1]))
    }
}

private final class LoadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
