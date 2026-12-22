import XCTest
@testable import Cotabby

/// Timings of the work the word strip does for one key, printed and never asserted on: a busy
/// machine must not fail the build.
@MainActor
final class StripSpeedTests: XCTestCase {
    private static let prefixes = ["con", "canon", "bec", "thro", "comp", "wor", "partit", "recie"]

    /// 6,000 characters of ordinary prose, as a long field holds.
    private static let prose = String(
        String(repeating: "We shipped the report on time and moved on to the next part of the work. ", count: 90).prefix(6_000)
    )

    private static func dictionaryContents() throws -> String {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "frequency_dictionary_en_82_765", withExtension: "txt"))
        return [
            try String(contentsOf: url, encoding: .utf8), SymSpellCorrector.englishOverrides(),
            SymSpellCorrector.englishSupplement(), TechnicalVocabulary.spellingLines()
        ].joined(separator: "\n")
    }

    private static func loadedCorrector() throws -> SymSpellCorrector {
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: try dictionaryContents())
        return corrector
    }

    /// A writer's learned history: a few thousand different words, the commonest of the dictionary.
    private static func learnedPhrases() throws -> PersonalPhraseModel {
        let words = try dictionaryContents().split(separator: "\n").prefix(4_000).compactMap { $0.split(separator: " ").first }
        let phrases = PersonalPhraseModel(fileURL: nil)
        for start in stride(from: 0, to: words.count, by: 10) {
            phrases.learn(sentence: words[start..<min(start + 10, words.count)].joined(separator: " ") + ".")
        }
        return phrases
    }

    private func printSpeed(_ name: String, keys: Int, _ work: (Int) -> Void) {
        for key in 0..<Self.prefixes.count { work(key) }
        var timings: [Duration] = []
        for _ in 0..<5 {
            timings.append(ContinuousClock().measure { for key in 0..<keys { work(key) } })
        }
        let median = timings.sorted()[2]
        let milliseconds = Double(median.components.attoseconds) / 1e15 + Double(median.components.seconds) * 1_000
        print("SPEED \(name): \(String(format: "%.4f", milliseconds / Double(keys))) ms")
    }

    func test_speed_fuzzyAndNearMissForOneKey() throws {
        let corrector = try Self.loadedCorrector()

        printSpeed("fuzzyAndNearMiss", keys: 16) { key in
            let prefix = Self.prefixes[key % Self.prefixes.count]
            _ = corrector.fuzzyCompletions(of: prefix, limit: 10)
            _ = corrector.nearMissCompletions(of: prefix, limit: 10)
        }
        printSpeed("fuzzyOnly", keys: 16) { key in
            _ = corrector.fuzzyCompletions(of: Self.prefixes[key % Self.prefixes.count], limit: 10)
        }
    }

    func test_speed_predictMidWordWithTheModelsAnswer() throws {
        let corrector = try Self.loadedCorrector()
        let phrases = try Self.learnedPhrases()
        var sources = try XCTUnwrap(WordPredictionController.makeSources(
            model: NextWordModel.bundled(), symSpellCorrector: corrector, phrases: phrases
        ))
        let texts = Self.prefixes.map { Self.prose + " and then we " + $0 }
        let scores = LanguageModelFixture.scores(
            textBefore: texts[0], ["continue": 0.2, "consider": 0.1, "because": 0.1, "through": 0.1, "work": 0.1]
        )
        sources.languageModel = { _ in scores }

        printSpeed("predictMidWord", keys: 16) { key in
            _ = NextWordPredictor.predict(textBefore: texts[key % texts.count], sources: sources)
        }
    }
}
