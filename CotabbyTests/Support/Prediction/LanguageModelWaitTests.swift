import XCTest
@testable import Cotabby

/// How long the strip holds its first draw of a word for the language model's answer. The limit
/// follows how fast the model is on this Mac, within bounds.
final class LanguageModelWaitTests: XCTestCase {
    func test_beforeAnyPassIsTimed_theLimitIsTheShortOne() {
        XCTAssertEqual(LanguageModelWait.limit(typicalPassMilliseconds: nil), 0.05)
    }

    func test_onAFastMac_theLimitStaysTheShortOne() {
        // #given a pass of 11 ms: two of them and the overhead are well inside 50 ms
        XCTAssertEqual(LanguageModelWait.limit(typicalPassMilliseconds: 11), 0.05)
    }

    func test_onASlowerMac_theLimitLeavesRoomForAPassInProgressAndTheAnswers() {
        // #given a pass of 35 ms, as on the recorded work Mac
        let limit = LanguageModelWait.limit(typicalPassMilliseconds: 35)

        // #then an answer queued behind one other pass (70 ms) arrives inside the wait
        XCTAssertEqual(limit, 0.085, accuracy: 0.0001)
    }

    func test_onAVerySlowMac_theStripIsNotHeldPastWhatAWriterNotices() {
        XCTAssertEqual(LanguageModelWait.limit(typicalPassMilliseconds: 300), 0.12)
    }
}
