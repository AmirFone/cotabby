import XCTest
@testable import Cotabby

/// Timing guards for work that runs on every key or every read of the field. The ceilings are far
/// above what the code takes (tens of microseconds) so a busy test machine never trips them, and
/// far below what a writer would feel, so a change that makes this work slow by a large factor
/// fails here instead of showing up as lag. Medians, so one stall in the run does not count.
@MainActor
final class HotPathTimingTests: XCTestCase {
    /// The middle of `runs` timings of `work`, in milliseconds.
    private func medianMilliseconds(runs: Int = 41, _ work: () -> Void) -> Double {
        var timings: [Double] = []
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            work()
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        return timings.sorted()[runs / 2]
    }

    func test_readingAFullFieldWindow_withoutInvisibleBreaks_isFarUnderAMillisecond() {
        // #given the most text a field read returns (8,192 UTF-16 units each side of the caret)
        let field = String(repeating: "We shipped the report on time and moved on. ", count: 380)

        // #when it is read
        let milliseconds = medianMilliseconds { _ = InvisibleTextBreaks.readable(field, joinersEndLines: true) }

        // #then it costs next to nothing
        XCTAssertLessThan(milliseconds, 2, "a field read with no joiners took \(milliseconds) ms")
    }

    func test_readingAFullTeamsWindow_fullOfJoiners_staysUnderAFewMilliseconds() {
        // #given a long Teams thread with a joiner at every line
        let field = String(repeating: "Thanks, that works for me.\u{2060}", count: 600)

        // #when it is read
        let milliseconds = medianMilliseconds { _ = InvisibleTextBreaks.readable(field, joinersEndLines: true) }

        // #then it stays well under a frame
        XCTAssertLessThan(milliseconds, 8, "a field read full of joiners took \(milliseconds) ms")
    }

    func test_strip_withTheTypedWordOfferedBack_predictsInUnderFiveMilliseconds() {
        // #given a strip with the language model's answer, for a word typed in full
        let model = NextWordModelFixture.make(["": (100, [("the", 30), ("to", 20), ("go", 10)])])
        let text = "Every day I need"
        let scores = LanguageModelFixture.scores(textBefore: text, ["need": 0.5, "needed": 0.1, "needs": 0.05, "never": 0.02])
        var sources = NextWordPredictor.Sources(
            model: model, completions: { _, _ in ["need", "needed", "needs"] }, personal: { _ in nil },
            languageModel: { _ in scores }
        )
        sources.generalCount = { ["need", "needed", "needs", "never"].contains($0) ? 1 : 0 }

        // #when predicting for that key
        let milliseconds = medianMilliseconds { _ = NextWordPredictor.predict(textBefore: text, sources: sources) }

        // #then the strip's own work is a small part of the time between two keys
        XCTAssertLessThan(milliseconds, 5, "a prediction took \(milliseconds) ms")
    }

    func test_myWordsLine_isReadyWithoutBuildingIt_onEveryKey() {
        // #given a full list
        let suiteName = "cotabby.test.timing.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let words = MyWords(defaults: defaults)
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        for index in 0..<200 {
            words.add("word" + String(letters[index / 26]) + String(letters[index % 26]))
        }

        // #when the line is asked for a thousand times, as the model's service does on every key
        let milliseconds = medianMilliseconds(runs: 11) { for _ in 0..<1_000 { _ = words.modelLine } }

        // #then a thousand reads cost less than a millisecond or two
        XCTAssertLessThan(milliseconds, 2, "1,000 reads of the line took \(milliseconds) ms")
    }
}
