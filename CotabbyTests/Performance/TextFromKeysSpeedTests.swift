import XCTest
@testable import Cotabby

@MainActor
final class TextFromKeysSpeedTests: XCTestCase {
    private static let field = String(repeating: "I think the report for the team is nearly ready to send out today. ", count: 90)
    private static let sentence = "and we can look over the numbers together after lunch if you like, "
        + "or later this week when things are calmer for both of us here"

    /// The read that follows a click in an app that rewrote the start of what was typed, so that
    /// both passes over the typed letters run.
    func test_speed_catchUpWithTheKeys() {
        for count in [8, 20, 60] {
            let typed = String(Self.sentence.prefix(count))
            var keys = TextFromKeys()
            keys.settle(on: nil)
            for character in typed { keys.apply { $0 + String(character) } }
            _ = keys.catchUp(with: Self.field)
            let read = Self.field + "> " + typed.dropLast(2)
            var caughtUp = true
            SpeedMeasure.report("catchUp.\(count)letters", calls: 200) {
                var copy = keys
                caughtUp = copy.catchUp(with: read)
            }
            XCTAssertFalse(caughtUp)
            var copy = keys
            XCTAssertTrue(copy.catchUp(with: Self.field + typed.dropLast(2)))
            XCTAssertEqual(copy.text, Self.field + typed)
        }
    }
}

extension TextFromKeysSpeedTests {
    /// Why the tail is built only when the last characters match: two equal strings end in an equal
    /// character, also where letters join what is in front of them.
    func test_equalTails_alwaysEndInAnEqualCharacter() {
        let pieces = ["a", "e", " ", "\u{0301}", "\u{00E9}", "\r", "\n", "\u{200D}", "\u{1F469}", "\u{1F1FA}", "\u{1100}", "\u{1161}"]
        var generator = SeededGenerator(state: 37)
        func random() -> String {
            (0..<Int.random(in: 0...4, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
        }
        var matches = 0
        for _ in 0..<200_000 {
            let grown = random(), end = random()
            let full = String(grown.suffix(3)) == end
            XCTAssertEqual(grown.last == end.last && full, full)
            if full { matches += 1 }
        }
        XCTAssertGreaterThan(matches, 100)
    }

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }
}
