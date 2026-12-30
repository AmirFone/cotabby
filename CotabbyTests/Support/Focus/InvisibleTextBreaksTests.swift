import XCTest
@testable import Cotabby

/// Pins how invisible line separators in field text are read: as breaks of the same length, so
/// words on either side stay apart and every position in the text still points at the same place.
final class InvisibleTextBreaksTests: XCTestCase {
    func test_wordJoinerBetweenLines_becomesALineBreak() {
        // #given a two-line message as Teams hands it over
        let field = "Thanks!\u{2060}Also the report"

        // #when it is read
        let read = InvisibleTextBreaks.readable(field, joinersEndLines: true)

        // #then the lines are apart
        XCTAssertEqual(read, "Thanks!\nAlso the report")
    }

    func test_theFillerAnEditorPutsAtTheCaret_isNoLineBreak() {
        // #given a word typed behind inline code: the editor Teams uses holds the place of the caret there
        // with seven joiners in a row
        let filler = String(repeating: "\u{2060}", count: 7)

        // #when it is read
        let read = InvisibleTextBreaks.readable("The function run_all\(filler) shoud", joinersEndLines: true)

        // #then the word is in the middle of the line, as it is on screen
        XCTAssertEqual(read, "The function run_all" + String(repeating: " ", count: 7) + " shoud")
    }

    func test_everyInvisibleBreak_keepsTheTextTheSameLength() {
        // #given each kind of invisible break, with a caret position after it
        let field = "a\u{2060}\u{2060}b\u{FEFF}c\u{200B}d"
        let caret = (field as NSString).length

        // #when it is read
        let read = InvisibleTextBreaks.readable(field, joinersEndLines: true)

        // #then positions measured in the field are still positions in what was read
        XCTAssertEqual((read as NSString).length, caret)
        XCTAssertEqual(read.count, field.count)
        XCTAssertEqual(read, "a\n\nb\nc d")
    }

    func test_whatStandsInForAMentionOrAPicture_endsTheWordBeforeIt() {
        // #given a word typed straight after a mention chip, as a web editor reports it
        let read = InvisibleTextBreaks.readable("Hi \u{FFFC}teh", joinersEndLines: false)

        // #then the word is the word, and the chip is still a chip: read as a space it would be
        // deleted and typed again as one by the first fix of the word before it
        XCTAssertEqual(read, "Hi \u{FFFC}teh")
        XCTAssertEqual(CurrentWordExtractor.extract(from: read)?.word, "teh")
        XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "teh\u{FFFC}"))
    }

    func test_emptyTextAndTextOfJoinersOnly_areReadSafely() {
        XCTAssertEqual(InvisibleTextBreaks.readable("", joinersEndLines: true), "")
        XCTAssertEqual(InvisibleTextBreaks.readable("\u{2060}\u{2060}\u{2060}", joinersEndLines: true), "\n\n\n")
    }

    func test_joinerBesideAnEmojiOrAnAccent_keepsEveryPositionInPlace() {
        // #given joiners next to a character of two UTF-16 units and a decomposed accent
        let field = "🙂\u{2060}cafe\u{301}\u{2060}ok"

        // #when it is read
        let read = InvisibleTextBreaks.readable(field, joinersEndLines: true)

        // #then the length in UTF-16 units, which positions are counted in, is the same
        XCTAssertEqual((read as NSString).length, (field as NSString).length)
        XCTAssertEqual(read, "🙂\ncafe\u{301}\nok")
    }

    func test_joinerAfterACarriageReturn_keepsTheUTF16Length() {
        // #given a carriage return followed by a joiner, which becomes one "\r\n" character
        let field = "line\r\u{2060}next"

        // #when it is read
        let read = InvisibleTextBreaks.readable(field, joinersEndLines: true)

        // #then positions, counted in UTF-16 units, still line up
        XCTAssertEqual((read as NSString).length, (field as NSString).length)
    }

    func test_outsideTeams_joinersAreSpaces() {
        // #given a web editor's anchors: joiners where bold ended, a byte-order mark by a mention
        let field = "see the\u{2060}\u{2060}report for @Dana\u{FEFF} today"

        // #when it is read for an app other than Teams
        let read = InvisibleTextBreaks.readable(field, joinersEndLines: false)

        // #then the words stay apart and no line ends
        XCTAssertEqual(read, "see the  report for @Dana  today")
        XCTAssertEqual((read as NSString).length, (field as NSString).length)
    }

    func test_onlyTeams_hasJoinersThatEndLines() {
        XCTAssertTrue(InvisibleTextBreaks.joinersEndLines(bundleIdentifier: "com.microsoft.teams2"))
        XCTAssertTrue(InvisibleTextBreaks.joinersEndLines(bundleIdentifier: "com.microsoft.teams"))
        XCTAssertFalse(InvisibleTextBreaks.joinersEndLines(bundleIdentifier: "com.google.Chrome"))
        XCTAssertFalse(InvisibleTextBreaks.joinersEndLines(bundleIdentifier: nil))
    }

    func test_textWithoutInvisibleBreaks_isLeftAsItIs() {
        // #given ordinary text with an emoji joined by a zero-width joiner
        let field = "see you soon 👩\u{200D}💻"

        // #when it is read
        let read = InvisibleTextBreaks.readable(field, joinersEndLines: true)

        // #then nothing changed
        XCTAssertEqual(read, field)
    }

    func test_nonBreakingSpaces_areReadAsPlainSpaces() {
        // #given a line an editable web page ends in a non-breaking space, and the narrow kinds
        let field = "see you\u{00A0}soon\u{202F}then\u{2007}now\u{00A0}"

        // #when it is read
        let read = InvisibleTextBreaks.readable(field, joinersEndLines: false)

        // #then every one is the plain space, in the same place
        XCTAssertEqual(read, "see you soon then now ")
        XCTAssertEqual(read.utf16.count, field.utf16.count)
    }

    func test_typedNonBreakingSpace_isTheSpaceARead_gives() {
        XCTAssertEqual(InvisibleTextBreaks.readable(Character("\u{00A0}")), " ")
        XCTAssertEqual(InvisibleTextBreaks.readable(Character("a")), "a")
        XCTAssertEqual(InvisibleTextBreaks.readable(Character("👩\u{200D}💻")), "👩\u{200D}💻")
    }

    // MARK: - A smiley drawn in the line

    /// A chat app draws a smiley as a picture, and tells it as a joiner and two line breaks. The texts are
    /// as the app told them, with other words in them.
    private let smiley = "\u{2060}\n\n"
    private let filler = String(repeating: "\u{2060}", count: 7)

    private func read(_ text: String) -> String {
        let read = InvisibleTextBreaks.readable(text, joinersEndLines: true)
        XCTAssertEqual(read.utf16.count, text.utf16.count, "every position stays where it was")
        return read
    }

    func test_aSmileyInASentence_doesNotEndTheLine() {
        // #given a sentence that goes on behind a smiley, just typed and as told a moment later
        for text in ["We tell them \(smiley)\(filler)\u{A0}", "We tell them \(smiley)\u{A0}", "We tell them \(smiley)\(filler)"] {
            // #then no line ends there, and the next word is given no capital
            XCTAssertFalse(read(text).contains(where: \.isNewline), text.debugDescription)
            XCTAssertFalse(SentenceCapitalization.isSentenceStart(read(text)), text.debugDescription)
        }
    }

    func test_twoSmileysInASentence_doNotEndTheLine() {
        XCTAssertFalse(read("it works \(smiley)\u{A0}\(smiley)\u{A0}and").contains(where: \.isNewline))
        XCTAssertFalse(read("it works \(smiley)\(smiley)\u{A0}and").contains(where: \.isNewline))
    }

    func test_aLineThatEndsInASmiley_stillEnds() {
        // #given a new line typed behind a smiley, which the app tells with the same two breaks
        XCTAssertTrue(SentenceCapitalization.isSentenceStart(read("See you there \(smiley)")))
        XCTAssertTrue(read("See you there \(smiley)two").hasSuffix("\ntwo"))
        XCTAssertTrue(read("See you there \(smiley)\(smiley)two").hasSuffix("\ntwo"))
    }

    func test_aSmileyThatBeginsALine_leavesTheNextWordItsCapital() {
        XCTAssertTrue(SentenceCapitalization.isSentenceStart(read("six\n\(smiley)\(filler)\u{A0}")))
        XCTAssertTrue(SentenceCapitalization.isSentenceStart(read("\(smiley)\u{A0}")))
    }
}
