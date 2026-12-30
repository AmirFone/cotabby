import XCTest
@testable import Cotabby

/// How often the next word's strip is ready at the Space, and what the model has to do for it, with a real
/// model and a writer who types 150 ms a key. Prints `SPEED` lines; needs `TEST_RUNNER_WORD_LM_FILE`.
@MainActor
final class StripReadinessSpeedTests: XCTestCase {
    private static let text = """
    I looked at the numbers again this morning and they still do not match what the other team sent us last week. \
    The import runs every night but two of the tables were empty when it started, so the report shows nothing for \
    those days. I think we should run it once more by hand and then compare the totals before anyone else uses them. \
    Can you check whether the new version is already on the server? If it is not there yet we can wait until tomorrow.
    """

    func test_speed_stripReadyAtTheSpace() throws {
        guard let path = ProcessInfo.processInfo.environment["WORD_LM_FILE"] else {
            throw XCTSkip("Set TEST_RUNNER_WORD_LM_FILE to run against a real model")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let profiler = InferenceProfiler(fileURL: file, secondsBetweenWrites: 0)
        let service = WordLanguageModelService(
            modelURL: URL(fileURLWithPath: path), wordListURLs: WordLanguageModelService.bundledWordListURLs(), profiler: profiler
        )
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "frequency_dictionary_en_82_765", withExtension: "txt"))
        corrector.loadForTesting(contents: try String(contentsOf: url, encoding: .utf8))
        let sources = try XCTUnwrap(WordPredictionController.makeSources(
            model: NextWordModel.bundled(), symSpellCorrector: corrector, phrases: PersonalPhraseModel(fileURL: nil), languageModel: service
        ))
        func words(for text: String) -> [String] {
            let words = NextWordPredictor.predict(textBefore: text, sources: sources)?.words ?? []
            service.prepare(forTextBefore: text, shown: words)
            return words
        }
        func pause(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        service.warmUp()
        let loaded = Date().addingTimeInterval(60)
        while service.scores(forTextBefore: "I ") == nil, Date() < loaded { pause(0.02) }

        var typed = "", ready = 0, picks = 0, finished = 0
        for (index, word) in Self.text.split(separator: " ").map(String.init).enumerated() {
            var picked = false
            for letter in word {
                typed.append(letter)
                let shown = words(for: typed)
                pause(0.15)
                // Every third word is taken from the strip as soon as it leads there.
                let letters = typed.reversed().prefix { $0.isLetter }.count
                if index % 3 == 0, letters > 0, letters < word.count, shown.first == word {
                    typed = String(typed.dropLast(letters)) + word
                    (picked, picks) = (true, picks + 1)
                    break
                }
            }
            typed += " "
            finished += 1
            _ = words(for: typed)
            if !service.isAnswerPending(forTextBefore: typed) { ready += 1 }
            pause(picked ? 0.25 : 0.15)
        }
        pause(0.3)
        profiler.waitUntilWritten()
        let runs = String(bytes: profiler.contents(), encoding: .utf8)?.split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { $0["event"] as? String == "pass" && $0["kind"] as? String != "load" && ($0["decodes"] as? Int ?? 0) > 0 } ?? []
        let busy = runs.compactMap { $0["total"] as? Double }.reduce(0, +)
        print("SPEED strip ready at the Space: \(ready) of \(finished) (\(picks) picked)")
        print("SPEED model runs: \(runs.count), busy \(Int(busy)) ms, \(String(format: "%.1f", Double(runs.count) / Double(finished))) a word")
        XCTAssertGreaterThan(ready, 0)
    }
}
