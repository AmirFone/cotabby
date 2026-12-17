import XCTest
@preconcurrency @testable import Cotabby

/// What a key or a click that moves the writer leaves behind for the next word they type.
extension SuggestionCoordinatorSpellingModelTests {

    private func waitForTheStrip(_ writer: SimulatedWriter) async throws {
        for _ in 0..<40 where !writer.strip.isUp { try await Task.sleep(for: .milliseconds(50)) }
    }

    func test_escapeOnTheStrip_thenArrowsToAnotherLine_thenAWord_drawsAStripThere() async throws {
        // #given a strip for a word at the end of a message, dismissed with Escape
        let writer = try makeWriter(session: .steady)
        defer { writer.stop() }
        await writer.clickAtTheEnd()
        await writer.type("I want to go home.\n\nThen I want to sho")
        try await waitForTheStrip(writer)
        XCTAssertTrue(writer.strip.isUp, "No strip to dismiss")
        await writer.escape()
        XCTAssertFalse(writer.strip.isUp)

        // #when the writer walks back with the arrows to the empty line and starts a word there
        await writer.arrow(left: true, "Then I want to sho".count + 1)
        XCTAssertEqual(writer.field.before, "I want to go home.\n")
        await writer.type("sho")
        try await waitForTheStrip(writer)

        // #then the word gets its strip, as it would after a click
        XCTAssertTrue(writer.strip.isUp, "Escape for the old word silenced the new one")
    }

    func test_clickOnAStripWord_withTheCaretInFrontOfAnExistingWord_typesTheWordInFrontOfIt() async throws {
        // #given a new word begun in front of `the`
        let writer = try makeWriter(session: .steady)
        defer { writer.stop() }
        await writer.clickAtTheEnd()
        await writer.type("I know the name is here")
        let clicked = await writer.click(after: "I know ")
        XCTAssertTrue(clicked)
        await writer.type("wo")
        try await waitForTheStrip(writer)
        let word = try XCTUnwrap(writer.strip.words.first, "No strip for `wo`")

        // #when the writer clicks the first word of the strip with the mouse
        let picked = await writer.clickAPanelWord(0)
        await writer.settle()

        // #then the word is typed there, with the space that keeps it apart from `the`
        XCTAssertTrue(picked)
        XCTAssertEqual(writer.field.text, "I know \(word) the name is here")
    }
}
