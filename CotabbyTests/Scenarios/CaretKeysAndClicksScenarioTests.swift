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

    func test_arrowsInsideALine_thenWordsAtOnce_inAnAppFarBehind_noFixLandsOnAnotherWord() async throws {
        // How far the app has got when each key comes is a matter of milliseconds.
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<12 { group.addTask { @MainActor in await self.typeBehindTheArrows(pace: .milliseconds(14 + index)) } }
        }
    }

    private func typeBehindTheArrows(pace: Duration) async {
        // #given a word typed in the middle of a line, in an app 400 ms behind
        guard let writer = try? makeWriter(session: .fast) else { return XCTFail("no writer") }
        defer { writer.stop() }
        writer.field.readLag = 0.4
        writer.pace = pace
        writer.field.set(before: "we would next week", after: "")
        guard await writer.click(after: "we would ") else { return XCTFail("no click") }
        await writer.settle()
        await writer.type("however ")

        // #when the writer moves on with the arrows and types words with slips before any read shows it
        await writer.arrow(left: false, 5)
        await writer.type("freind untill recieve ")
        await writer.settle()
        await writer.settle()

        // #then each word is the one typed or its fix, whether or not the app came around in time
        let words = writer.field.text.split(separator: " ").map(String.init)
        let allowed = [["we"], ["would"], ["however"], ["next"], ["freind", "friend"], ["untill", "until"], ["recieve", "receive"], ["week"]]
        XCTAssertTrue(words.count == allowed.count && zip(words, allowed).allSatisfy { $1.contains($0) }, "\(pace): \(writer.field.text)")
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
