import XCTest
@testable import Cotabby

/// Every prediction first asks whether the writer is typing in another language.
final class OtherLanguageSpeedTests: XCTestCase {
    func test_speed_otherLanguageCheckAtTheEndOfALongField() throws {
        let model = try XCTUnwrap(NextWordModel.bundled())
        let text = String(repeating: "We shipped the report on time, and then moved on. ", count: 120) + "The next one is abou"
        let rounds = 2_000
        var foreign = 0

        let elapsed = ContinuousClock().measure {
            for _ in 0..<rounds where NextWordPredictor.isOtherLanguage(text, model: model) {
                foreign += 1
            }
        }

        XCTAssertEqual(foreign, 0)
        print("SPEED other-language-check: \(elapsed / rounds / .milliseconds(1)) ms")
    }
}
