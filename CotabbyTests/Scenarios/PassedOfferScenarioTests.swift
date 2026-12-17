import XCTest
@preconcurrency @testable import Cotabby

/// A writer in the middle of a thought types straight past the spelling bar. The slip must come
/// back when they stop, whatever the pace of the app, and never get in the way of one who does not.
extension SuggestionCoordinatorSpellingModelTests {

    private func writer(readLag: TimeInterval = 0) throws -> SimulatedWriter {
        let writer = try makeWriter(session: .steady)
        writer.field.readLag = readLag
        return writer
    }

    /// The first slip of the list the engine is unsure about, with what it offers first.
    private func unsureSlip(after start: String, excluding other: String? = nil) throws -> (slip: String, fix: String) {
        let rig = try makeRig(text: "")
        let settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        for slip in ["anwer", "worng", "sectiosn", "tlaking", "soruce", "wirth", "fomr", "faild", "thoese", "cahes", "enxt", "hwo"]
        where slip != other {
            let decision = TypoGateInputs(
                dependencies: rig.coordinator.spellingEngineDependencies, precedingText: start + slip + " ", textAfter: ""
            ).decide(settings: settings)
            switch decision {
            case let .offerCorrection(_, fix): return (slip, fix)
            case let .offerRankedCorrection(_, options), let .offerChoices(_, options):
                if let fix = options.first?.term { return (slip, fix) }
            default: continue
            }
        }
        throw XCTSkip("The engine is sure of every slip in the list")
    }

    func test_slipTypedPastTheBar_comesBackAtThePause_inEveryKindOfApp() async throws {
        let start = "I looked at all of it and the "
        let (slip, fix) = try unsureSlip(after: start)
        for lag in [0, 0.12, 0.35] {
            // #given the slip and the rest of the thought typed without stopping
            let writer = try writer(readLag: lag)
            defer { writer.stop() }
            await writer.clickAtTheEnd()
            await writer.type(start + slip + " was not in the list ")
            XCTAssertFalse(writer.card.isUp, "The card came up while the writer was typing (lag \(lag))")

            // #when the writer stops to think
            for _ in 0..<40 where !writer.card.isUp { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(writer.card.words.contains(fix), "Nothing came back for \(slip) (lag \(lag)): \(writer.card.words)")

            // #then Tab fixes it where it stands, and the text after it is as typed
            try await Task.sleep(for: .milliseconds(400))
            await writer.tab()
            try await Task.sleep(for: .milliseconds(200))
            await writer.settle()
            XCTAssertEqual(writer.field.text, start + fix + " was not in the list ", "lag \(lag)")
        }
    }

    func test_slipTypedPastTheBar_writerTypesOnWithTheCardUp_losesNoKey() async throws {
        let start = "I looked at all of it and the "
        let (slip, _) = try unsureSlip(after: start)
        let writer = try writer()
        defer { writer.stop() }
        await writer.clickAtTheEnd()
        await writer.type(start + slip + " was not in the list ")
        for _ in 0..<40 where !writer.card.isUp { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(writer.card.isUp)

        // #when the writer carries on and stops again
        await writer.type("that you sent me ")
        XCTAssertFalse(writer.card.isUp)
        try await Task.sleep(for: .milliseconds(1_400))

        // #then every key is in the text and the same slip is not asked about again
        XCTAssertEqual(writer.field.text, start + slip + " was not in the list that you sent me ")
        XCTAssertFalse(writer.card.isUp)
    }

    func test_firstWordWavedAwayInOneMessage_isOfferedAgainInTheNext() async throws {
        // #given a message that starts with a slip Cotabby is not sure about
        for slip in ["wirth", "nect", "thoese", "cahes", "hwo", "fomr", "tlaking"] {
            let writer = try writer(readLag: 0.35)
            defer { writer.stop() }
            await writer.clickAtTheEnd()
            await writer.type(slip + " ")
            for _ in 0..<60 where !writer.bar.isUp { try await Task.sleep(for: .milliseconds(25)) }
            guard writer.bar.isUp else { continue }

            // #when its offer is waved away, the message sent, and the next one starts the same way
            await writer.escape()
            XCTAssertFalse(writer.bar.isUp)
            await writer.send()
            await writer.settle()
            await writer.type(slip + " ")

            // #then the slip is offered a fix like any other
            for _ in 0..<80 where !writer.bar.isUp { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertTrue(writer.bar.isUp, "\(slip): nothing offered, the field reads \(writer.field.text)")
            return
        }
        XCTFail("No slip in the list gets a bar as a first word")
    }

    func test_aKeyTakenByTheBar_startsTheWait_soTheCardDoesNotComeUpInTheMiddleOfAPick() async throws {
        // #given a slip typed past, and a second word whose bar is up right at the Space
        let start = "I looked at all of it and the "
        let (first, _) = try unsureSlip(after: start)
        let (second, secondFix) = try unsureSlip(after: start + first + " was ", excluding: first)
        let writer = try writer()
        defer { writer.stop() }
        await writer.clickAtTheEnd()
        await writer.type(start + first + " was " + second + " ")
        for _ in 0..<60 where !writer.bar.words.contains(secondFix) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(writer.bar.words.contains(secondFix), "No bar for \(second): \(writer.bar.words)")

        // #when the writer takes the bar's fix 0.6 s after the Space
        try await Task.sleep(for: .milliseconds(600))
        guard await writer.takeFromTheBar(secondFix) else { return XCTFail("The bar went before the pick") }
        let pickedAt = ContinuousClock.now

        // #then the card for the first slip waits for a second of quiet after that key
        try await Task.sleep(until: pickedAt + .milliseconds(600), clock: .continuous)
        XCTAssertFalse(writer.card.isUp, "The card came up in the middle of a pick, \(writer.field.text)")
    }

    func test_slipWavedAwayWithEscape_isNotBroughtBackWhenTheWriterEndsItAgain() async throws {
        // #given a slip whose bar was closed with Escape
        let start = "I looked at all of it and the "
        let (slip, _) = try unsureSlip(after: start)
        let writer = try writer()
        defer { writer.stop() }
        await writer.clickAtTheEnd()
        await writer.type(start + slip + " ")
        for _ in 0..<60 where !writer.bar.isUp { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(writer.bar.isUp)
        await writer.escape()

        // #when they take the Space back and end the word again, and type on
        await writer.backspace()
        await writer.type(" was not in the list ")

        // #then nothing comes back for it when they stop
        try await Task.sleep(for: .milliseconds(1_800))
        XCTAssertFalse(writer.card.isUp, "A card asked about \(slip) after Escape: \(writer.card.words)")
    }
}
