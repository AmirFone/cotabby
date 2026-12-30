import CoreGraphics
import XCTest
@testable import Cotabby

final class FrozenCaretTests: XCTestCase {
    private let box = CGRect(x: 100, y: 190, width: 300, height: 40)
    private let second: UInt64 = 1_000_000_000

    private func caret(_ x: CGFloat, y: CGFloat = 200) -> CGRect { CGRect(x: x, y: y, width: 1, height: 20) }

    func test_anAppThatIsOnlyLate_isNotEstimated() {
        // #given a read a fifth of a second ago
        var place = FrozenCaret()
        place.noteRead("hello", caretRect: caret(150), frame: box, at: second)
        place.noteKey(at: second)

        // #then its own caret is the one to go by
        XCTAssertNil(place.caretRect(for: "hello there", at: second + second / 5))
    }

    func test_nothingTypedSince_isNotEstimated() {
        // #given an old read and the text it showed
        var place = FrozenCaret()
        place.noteRead("hello", caretRect: caret(150), frame: box, at: second)

        // #then the caret is where it was
        XCTAssertNil(place.caretRect(for: "hello", at: 9 * second))
    }

    func test_theWidthOfALetter_isMeasuredFromTheReads() {
        // #given reads that moved the caret 7 points a letter
        var place = FrozenCaret()
        for count in 0...4 {
            place.noteRead("hello".prefix(1) + String(repeating: "x", count: count), caretRect: caret(120 + 7 * CGFloat(count)), frame: box, at: second)
        }

        place.noteKey(at: second)

        // #then five letters more are 35 points further
        XCTAssertEqual(place.caretRect(for: "hxxxxyyyyy", at: 3 * second)?.minX ?? 0, 148 + 35, accuracy: 0.01)
    }

    func test_theSameReadAgain_doesNotEndTheFreeze() {
        // #given a read, and the very same answer a second later
        var place = FrozenCaret()
        place.noteRead("hello", caretRect: caret(150), frame: box, at: second)
        place.noteKey(at: second)
        place.noteRead("hello", caretRect: caret(150), frame: box, at: 2 * second)

        // #then the caret is still estimated
        XCTAssertNotNil(place.caretRect(for: "hello there", at: 2 * second))
    }

    func test_aNewRead_endsTheFreeze() {
        // #given a freeze
        var place = FrozenCaret()
        place.noteRead("hello", caretRect: caret(150), frame: box, at: second)

        place.noteKey(at: second)
        XCTAssertNotNil(place.caretRect(for: "hello there", at: 4 * second))

        // #when the app shows new text
        place.noteRead("hello there", caretRect: caret(190), frame: box, at: 5 * second)

        // #then its caret is the one to go by
        XCTAssertNil(place.caretRect(for: "hello there you", at: 5 * second))
    }

    func test_pastTheRightEdge_theLineGoesOnAtTheLeft() {
        // #given a caret 10 points from the edge of the box, at 8 points a letter
        var place = FrozenCaret()
        place.noteRead("hell", caretRect: caret(382), frame: box, at: second)
        place.noteRead("hello", caretRect: caret(390), frame: box, at: second)

        place.noteKey(at: second)

        // #then five letters on it is 30 points into the next line
        XCTAssertEqual(place.caretRect(for: "hello abcd", at: 3 * second)?.minX ?? 0, 130, accuracy: 0.01)
    }

    func test_aLongThoughtBeforeTheFirstLetters_isNoFreeze() {
        // #given a read, ten seconds of nothing, and four quick letters
        var place = FrozenCaret()
        place.noteRead("hello ", caretRect: caret(150), frame: box, at: second)
        for count in 0..<4 { place.noteKey(at: 11 * second + UInt64(count) * 50_000_000) }

        // #then the app is only late with them
        XCTAssertNil(place.milliseconds(at: 11 * second + 200_000_000, with: "hello ther"))
        XCTAssertNil(place.caretRect(for: "hello ther", at: 11 * second + 200_000_000))

        // #and frozen when it still shows none of them a second later, for that second
        XCTAssertEqual(place.milliseconds(at: 12 * second, with: "hello ther"), 1_000)
    }
}
