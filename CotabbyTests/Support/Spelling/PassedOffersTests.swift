import XCTest
@testable import Cotabby

final class PassedOffersTests: XCTestCase {
    private struct Word {
        let typed: String, options: [String], before: String
        init(_ typed: String, _ options: [String], _ before: String) { (self.typed, self.options, self.before) = (typed, options, before) }
    }

    private func offers(_ words: Word...) -> PassedOffers {
        var offers = PassedOffers()
        words.forEach { offers.note(typed: $0.typed, options: $0.options, textBefore: $0.before) }
        return offers
    }

    private func question(_ offers: PassedOffers, _ text: String) -> (line: FinishedSentence, flags: [SentenceFlag])? {
        offers.question(in: text) { _ in true }
    }

    func test_slipTypedPast_isAskedAboutInItsPlace() throws {
        // #given a slip that was offered a fix, and three more words typed after it
        let passed = offers(Word("worng", ["wrong", "wring"], "I think this is the "))

        // #when the writer stops after a word
        let asked = try XCTUnwrap(question(passed, "I think this is the worng build for staging "))

        // #then the card gets the end of the line, with the slip marked
        XCTAssertEqual(asked.line.sentence, "think this is the worng build for staging")
        XCTAssertEqual(asked.line.trailingWhitespace, " ")
        XCTAssertEqual(asked.flags.map { String(asked.line.sentence[$0.range]) }, ["worng"])
        XCTAssertEqual(asked.flags.applying(choices: ["wrong"], to: asked.line.sentence), "think this is the wrong build for staging")
    }

    func test_nothingIsAsked_insideAWord_rightAfterTheSlip_orOnceItIsFixed() {
        let passed = offers(Word("worng", ["wrong"], "this is the "))
        XCTAssertNil(question(passed, "this is the worng bui"))
        XCTAssertNil(question(passed, "this is the worng "))
        XCTAssertNil(question(passed, "this is the wrong build "))
        XCTAssertNil(question(passed, "this is the worngly build "))
        XCTAssertNil(question(passed, "this is the worng build\nand more "))
        XCTAssertNil(passed.question(in: "this is the worng build ") { _ in false })
    }

    func test_slipTooFarBackToFix_isNotAsked() {
        let passed = offers(Word("worng", ["wrong"], "this is the "))
        XCTAssertNil(question(passed, "this is the worng " + String(repeating: "build ", count: 22)))
    }

    func test_twoSlips_areAskedInReadingOrder_alsoWhenTheReachEndsInsideAWord() throws {
        // #given a long line, two slips near its end, the later one offered first
        let start = String(repeating: "deployment ", count: 12)
        let passed = offers(
            Word("sectiosn", ["sections"], start + "and the worng "),
            Word("worng", ["wrong"], start + "and the ")
        )
        let text = start + "and the worng sectiosn of the "

        let asked = try XCTUnwrap(question(passed, text))

        XCTAssertEqual(asked.flags.map(\.typed), ["worng", "sectiosn"])
        XCTAssertTrue(text.hasSuffix(asked.line.sentence + " "))
        XCTAssertEqual(asked.line.sentence, "deployment deployment and the worng sectiosn of the")
    }

    func test_eachPlaceIsAskedOnce_andAWordTypedPastTwiceOnTheCardIsTheWriters() {
        var passed = offers(Word("worng", ["wrong"], "this is the "))
        for _ in 0..<2 {
            let flags = question(passed, "this is the worng build ")?.flags ?? []
            XCTAssertEqual(flags.count, 1)
            passed.noteAsked(flags)
            XCTAssertNil(question(passed, "this is the worng build "))
            passed.note(typed: "worng", options: ["wrong"], textBefore: "this is the ")
        }
        XCTAssertNil(question(passed, "this is the worng build "))
    }

    func test_aMentionChipBetweenTheSlipAndTheCaret_isNotAsked_butOneBeforeTheSlipIs() {
        let passed = offers(Word("worng", ["wrong"], "this is the "))
        XCTAssertNil(question(passed, "this is the worng build for \u{FFFC} and then "))
        XCTAssertNotNil(question(passed, "\u{FFFC} this is the worng build for them "))
    }

    func test_namesAcronymsAndShortWords_areNotKept() {
        for word in ["Yardly", "dbT", "ig", "k8s"] {
            XCTAssertNil(question(offers(Word(word, ["other"], "for ")), "for \(word) and then "), word)
        }
    }

    func test_longField_whoseReadStartMoved_stillFindsThePlace() {
        // #given the offer was made when the read began further up
        let passed = offers(Word("worng", ["wrong"], String(repeating: "x", count: 900) + " this is the first "))
        XCTAssertNotNil(question(passed, "xxxxxxxxxx this is the first worng build "))
    }
}
