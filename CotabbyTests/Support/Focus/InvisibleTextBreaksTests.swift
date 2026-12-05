import XCTest
@testable import Cotabby

/// Pins how invisible line separators in field text are read: as breaks of the same length, so
/// words on either side stay apart and every position in the text still points at the same place.
final class InvisibleTextBreaksTests: XCTestCase {
    func test_wordJoinerBetweenLines_becomesALineBreak() {
        // #given a two-line message as Teams hands it over
        let field = "Thanks!\u{2060}Also the report"

        // #when it is read
        let read = InvisibleTextBreaks.readable(field)

        // #then the lines are apart
        XCTAssertEqual(read, "Thanks!\nAlso the report")
    }

    func test_everyInvisibleBreak_keepsTheTextTheSameLength() {
        // #given each kind of invisible break, with a caret position after it
        let field = "a\u{2060}\u{2060}b\u{FEFF}c\u{200B}d"
        let caret = (field as NSString).length

        // #when it is read
        let read = InvisibleTextBreaks.readable(field)

        // #then positions measured in the field are still positions in what was read
        XCTAssertEqual((read as NSString).length, caret)
        XCTAssertEqual(read.count, field.count)
        XCTAssertEqual(read, "a\n\nb\nc d")
    }

    func test_textWithoutInvisibleBreaks_isLeftAsItIs() {
        // #given ordinary text with a non-breaking space and an emoji joined by a zero-width joiner
        let field = "see you\u{00A0}soon 👩\u{200D}💻"

        // #when it is read
        let read = InvisibleTextBreaks.readable(field)

        // #then nothing changed
        XCTAssertEqual(read, field)
    }
}
