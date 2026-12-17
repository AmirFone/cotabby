import XCTest
@preconcurrency @testable import Cotabby

/// What the writer sees after an automatic fix is undone, and the shapes of text a finished word can
/// have that are not words (a list marker, a file name). Each test reaches the decision the way the
/// app does: `TypoGateInputs` over the coordinator's own dependencies, or a `SimulatedWriter`.
extension SuggestionCoordinatorSpellingModelTests {
    private func gateDecision(for text: String) throws -> TypoGateDecision {
        let rig = try makeRig(text: text)
        var settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        settings.autoApplyMinimumConfidence = rig.coordinator.autoFixModel?.threshold
        return TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: text, textAfter: "")
            .decide(settings: settings)
    }

    func test_loneLetterClosedByABracketAsAListMarker_isLeftAsTyped() throws {
        for text in ["See items (i) ", "i) ", "Steps:\ni) ", "i. "] {
            // #when the Space finishes a list marker
            let decision = try gateDecision(for: text)

            // #then nothing is typed over it
            if case let .applyCorrection(word, fix) = decision { XCTFail("\(text.debugDescription): \(word) made into \(fix)") }
        }
    }

    func test_pronounIBeforeAComma_isStillCapitalized() throws {
        // #when `i,` is finished with a Space
        let decision = try gateDecision(for: "so i, ")

        // #then the pronoun is capitalized as before
        guard case let .applyCorrection(_, fix) = decision else { return XCTFail("Got \(decision)") }
        XCTAssertEqual(fix, "I")
    }

    func test_fileNameWithAnExtensionNotInTheList_getsNoSpellingOffer() throws {
        for name in ["main.cpp", "setup.cfg", "photo.heic", "x.ipynb", "styles.scss", "notes.bak"] {
            // #when the Space finishes a file name
            let decision = try gateDecision(for: "see \(name) ")

            // #then no bar opens for its extension
            XCTAssertEqual(decision, .proceed, name)
        }
    }

    // MARK: - Fixes the writer undoes

    func test_certainMisspellingFixUndoneTwice_ofAWordFixedOften_isNotMadeAgain() async throws {
        // #given a writer who has had `dont` made into `don't` thirty times
        let writer = try makeWriter(session: .steady)
        defer { writer.stop() }
        for _ in 0..<30 { writer.memory.recordAccepted(typo: "dont", replacement: "don't") }
        await writer.clickAtTheEnd()
        await writer.type("I dont ")
        await writer.settle()
        XCTAssertEqual(writer.field.text, "I don't ")

        // #when they undo the fix, write on, and undo it in the next sentence too
        await writer.undo()
        await writer.settle()
        await writer.type(" know about that. We dont ")
        await writer.settle()
        XCTAssertEqual(writer.field.text, "I dont know about that. We don't ")
        await writer.undo()
        await writer.settle()
        await writer.type(" agree. They dont care ")
        await writer.settle()

        // #then the word stays as they wrote it
        XCTAssertEqual(writer.field.text, "I dont know about that. We dont agree. They dont care ")
    }

    func test_capitalAddedToAWord_undoneInTwoMessages_isNotAddedInTheNext() async throws {
        // #given a message that starts with `yeah`, which Cotabby capitalizes
        let writer = try makeWriter(session: .steady)
        defer { writer.stop() }
        await writer.clickAtTheEnd()
        await writer.type("yeah ")
        await writer.settle()
        XCTAssertEqual(writer.field.text, "Yeah ")

        // #when the writer undoes the capital and writes on, in this message and in the next
        await writer.undo()
        await writer.settle()
        await writer.type(" that works for me ")
        XCTAssertEqual(writer.field.text, "yeah that works for me ")
        await writer.send()
        await writer.settle()
        await writer.type("yeah ")
        await writer.settle()
        XCTAssertEqual(writer.field.text, "Yeah ")
        await writer.undo()
        await writer.settle()
        await writer.type(" that works too ")
        await writer.send()
        await writer.settle()
        await writer.type("yeah ")
        await writer.settle()

        // #then it is left as they write it
        XCTAssertEqual(writer.field.text, "yeah ")
    }
}
