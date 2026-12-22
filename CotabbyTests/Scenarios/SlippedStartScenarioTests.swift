import XCTest
@testable import Cotabby

/// A writer who begins the same word wrongly again and again, and has had it fixed each time.
/// The strip used to drop the word the moment their letters stopped being its start: on a record
/// of two weeks, a word they write all the time was in the strip at 98% of the strips drawn while
/// the letters began it right, and at 49% once a slip was in its start. These drive the real
/// dictionary, table and strip the way the writer types.
extension SuggestionCoordinatorSpellingModelTests {
    private func writerWhoSlipped(_ slips: [(typed: String, fixed: String)]) throws -> SimulatedWriter {
        let suite = "CotabbyTests.slippedStart.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let memory = PersonalCorrectionMemory(userDefaults: defaults)
        for slip in slips { memory.recordAccepted(typo: slip.typed, replacement: slip.fixed) }
        var sources = try XCTUnwrap(WordPredictionController.makeSources(
            model: NextWordModel.bundled(), symSpellCorrector: makeRig(text: "").coordinator.symSpellCorrector,
            phrases: PersonalPhraseModel(fileURL: nil)
        ))
        // As `CotabbyAppEnvironment` wires it.
        sources.wordMeantByStart = { memory.wordMeant(byStart: $0) }
        return try SimulatedWriter(rig: { try self.makeRig(text: "", focusModel: $0, inserter: $1) }, sources: sources, defaults: defaults)
    }

    private static let twoFixes = [(typed: "fisical", fixed: "physical"), (typed: "fisicle", fixed: "physical")]

    func test_wordTheWriterAlwaysBeginsWrongly_isTheTabWord_atLettersNoWordBeginsWith() async throws {
        // #given a writer whose slips beginning `fis` were fixed into the same word twice
        let writer = try writerWhoSlipped(Self.twoFixes)
        defer { writer.stop() }

        // #when they begin it the same way again
        await writer.type("The problem is in the fisi")
        await writer.settle()
        let shown = writer.strip.words

        // #then the strip leads with the word they meant, and Tab types it
        XCTAssertEqual(shown.first?.lowercased(), "physical", "strip: \(shown)")
        await writer.tab()
        await writer.settle()
        XCTAssertEqual(writer.field.text, "The problem is in the physical ")
    }

    func test_wordTheWriterAlwaysBeginsWrongly_isOneKeyAway_atLettersOtherWordsBeginWith() async throws {
        // #given the same writer
        let writer = try writerWhoSlipped(Self.twoFixes)
        defer { writer.stop() }

        // #when their letters are also the start of ordinary words
        await writer.type("The problem is in the fis")
        await writer.settle()
        let shown = writer.strip.words.map { $0.lowercased() }

        // #then the Tab word is still one of those, and the word meant is right behind it
        XCTAssertEqual(shown.first?.hasPrefix("fis"), true, "strip: \(shown)")
        XCTAssertEqual(shown.dropFirst().first, "physical", "strip: \(shown)")
    }

    func test_oneFixOnly_leavesTheStripAsItWas() async throws {
        // #given a writer whose slip of that start was fixed only once
        let writer = try writerWhoSlipped([(typed: "fisical", fixed: "physical")])
        defer { writer.stop() }

        // #when they begin the word that way again
        await writer.type("The problem is in the fisi")
        await writer.settle()

        // #then once is not yet a habit, and the strip does not guess it
        XCTAssertFalse(writer.strip.words.map { $0.lowercased() }.contains("physical"), "strip: \(writer.strip.words)")
    }
}
