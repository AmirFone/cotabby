import XCTest
@testable import Cotabby

/// Long, messy documents typed from the first key to the last, with every letter, slip, pick, click
/// and deletion of a real session, and the whole text compared at the end.
///
/// The documents are `Documents/*.txt`; adding a file adds a test case. A file is what the writer
/// types, a line `=== EXPECT`, and the text the field must hold afterwards. Between the keys:
///
/// - `⟦pick word⟧` types the word until the strip offers it, takes it there (it ends in a space)
/// - `⟦fix word⟧` takes the word from the spelling bar (it ends in a space)
/// - `⟦after text⟧` clicks right after that text, `⟦end⟧` clicks at the end
/// - `⟦left 5⟧`, `⟦right 5⟧` press that arrow five times
/// - `⟦delete 3⟧` presses Backspace three times, `⟦deleteWord⟧` Option+Delete
/// - `⟦paste text⟧` pastes it
/// - `⟦send⟧` presses Return in a chat box, which empties it; what was sent is expected above a
///   line `⏎`
/// - `{address}` is an email address, written out here so the files hold none
///
/// Lines starting with `##` say what the document is about. The text is written for the test:
/// nobody's real writing belongs here.
extension SuggestionCoordinatorSpellingModelTests {
    struct TypedDocument {
        let name: String
        let script: String
        let expected: String
    }

    /// How the app in front behaves and how fast the writer is.
    ///
    /// The gaps are a real writer's (200 words a minute is one key every 60 ms). Much shorter ones
    /// test nothing: the app's own waits for the field are 10 to 30 ms, so a key every 5 ms means
    /// the field is never read at all.
    enum Session: String, CaseIterable {
        case steady, fast, slowApp, unevenApp, freezingApp, quotedReply, cutQuoteReply

        var pace: Duration { self == .fast ? .milliseconds(35) : .milliseconds(70) }
        var readLag: TimeInterval { self == .slowApp || self == .freezingApp ? 0.12 : 0 }
        var unevenLags: [TimeInterval] { self == .unevenApp ? [0.02, 0.18, 0.05, 0.25, 0, 0.09, 0.3] : [] }
    }

    /// The writers mostly wait, so several type at once on the one main thread. More than this
    /// and they would slow each other down into a kind of Mac nobody has.
    private static let writersAtOnce = 8

    static func documents() throws -> [TypedDocument] {
        let urls = Bundle(for: SuggestionCoordinatorSpellingModelTests.self).urls(forResourcesWithExtension: "txt", subdirectory: nil) ?? []
        // `TEST_RUNNER_COTABBY_DOCUMENT=doc-02 xcodebuild test …` types one document, to look into it.
        let wanted = ProcessInfo.processInfo.environment["COTABBY_DOCUMENT"] ?? "doc-"
        // With `TEST_RUNNER_COTABBY_REPEAT=8` as well, eight writers type it at once: for a failure
        // that shows only now and then.
        let times = ProcessInfo.processInfo.environment["COTABBY_REPEAT"].flatMap(Int.init) ?? 1
        let chosen = urls.filter { $0.lastPathComponent.hasPrefix(wanted) }.sorted { $0.path < $1.path }
        return try (0..<times).flatMap { _ in chosen }.map { url in
            let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "{address}", with: sampleAddress)
            let lines = text.components(separatedBy: "\n").filter { !$0.hasPrefix("##") }
            let parts = lines.joined(separator: "\n").components(separatedBy: "\n=== EXPECT\n")
            guard parts.count == 2 else { throw XCTSkip("\(url.lastPathComponent) has no EXPECT line") }
            let expected = parts[1].hasSuffix("\n") ? String(parts[1].dropLast()) : parts[1]
            return TypedDocument(name: url.lastPathComponent, script: parts[0], expected: expected)
        }
    }

    func makeWriter(session: Session) throws -> SimulatedWriter {
        let suite = "CotabbyTests.document.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let sources = try XCTUnwrap(WordPredictionController.makeSources(
            model: NextWordModel.bundled(), symSpellCorrector: makeRig(text: "").coordinator.symSpellCorrector,
            phrases: PersonalPhraseModel(fileURL: nil)
        ))
        let writer = try SimulatedWriter(
            rig: { try self.makeRig(text: "", focusModel: $0, inserter: $1) }, sources: sources, defaults: defaults
        )
        writer.pace = session.pace
        writer.field.readLag = session.readLag
        if session == .freezingApp { writer.field.habits.insert(.freezes) }
        if session == .quotedReply || session == .cutQuoteReply { writer.field.habits.insert(.quotesAMessage) }
        writer.field.quotesALongMessage = session == .cutQuoteReply
        if !session.unevenLags.isEmpty { writer.field.unevenLags = session.unevenLags }
        return writer
    }

    /// Plays the script. Returns what could not be done (a pick or a click with nothing there).
    private func play(_ script: String, on writer: SimulatedWriter) async -> [String] {
        var failures: [String] = []
        var rest = Substring(script)
        while let open = rest.firstIndex(of: "⟦"), let close = rest[open...].firstIndex(of: "⟧") {
            await writer.type(String(rest[..<open]))
            let command = rest[rest.index(after: open)..<close].split(separator: " ", maxSplits: 1).map(String.init)
            let argument = command.count > 1 ? command[1] : ""
            switch command[0] {
            case "pick": await writer.pick(argument)
            case "fix": if await !writer.takeFromTheBar(argument) { failures.append("no bar with \(argument)") }
            case "after": if await !writer.click(after: argument) { failures.append("nothing to click after \(argument)") }
            case "end": await writer.clickAtTheEnd()
            case "delete": await writer.backspace(Int(argument) ?? 1)
            case "left", "right": await writer.arrow(left: command[0] == "left", Int(argument) ?? 1)
            case "paste": await writer.paste(argument)
            case "send": await writer.send()
            case "deleteWord": await writer.deleteWord()
            default: failures.append("unknown command \(command[0])")
            }
            rest = rest[rest.index(after: close)...]
        }
        await writer.type(String(rest))
        await writer.settle()
        await writer.settle()
        return failures
    }

    /// Types every document in one kind of session; each wrong line of each result is one failure.
    private func typeAllDocuments(_ session: Session) async throws {
        let documents = try Self.documents()
        XCTAssertFalse(documents.isEmpty, "The documents are not in the test bundle")
        var waiting = documents[...]
        await withTaskGroup(of: Void.self) { group in
            for document in waiting.prefix(Self.writersAtOnce) { group.addTask { @MainActor in await self.type(document, session) } }
            waiting = waiting.dropFirst(Self.writersAtOnce)
            while await group.next() != nil {
                guard let document = waiting.popFirst() else { continue }
                group.addTask { @MainActor in await self.type(document, session) }
            }
        }
    }

    private func type(_ document: TypedDocument, _ session: Session) async {
        // #given an empty field
        guard let writer = try? makeWriter(session: session) else { return XCTFail("\(document.name): no writer") }

        await writer.clickAtTheEnd()

        // #when the whole document is typed
        let failures = await play(document.script, on: writer)

        // #then the field holds exactly the text meant
        failures.forEach { XCTFail("\(document.name) [\(session)]: \($0)") }
        let got = (writer.sent + [writer.field.text]).joined(separator: "\n⏎\n").components(separatedBy: "\n"), want = document.expected.components(separatedBy: "\n")
        for index in 0..<max(got.count, want.count) {
            let (gotLine, wantLine) = (index < got.count ? got[index] : "<no line>", index < want.count ? want[index] : "<no line>")
            if gotLine != wantLine {
                // From a little before the first difference: a line can be a whole paragraph.
                let same = max(0, zip(gotLine, wantLine).prefix { $0 == $1 }.count - 25)
                let (gotPart, wantPart) = (gotLine.dropFirst(same).prefix(90), wantLine.dropFirst(same).prefix(90))
                XCTFail("\(document.name) [\(session)] line \(index + 1)\n  want: …\(wantPart)\n  got:  …\(gotPart)")
                // `TEST_RUNNER_COTABBY_TRAIL=1`: the keys, reads and edits around the first wrong edit.
                if ProcessInfo.processInfo.environment["COTABBY_TRAIL"] != nil { print("TRAIL \(document.name)", writer.field.wholeTrail.joined(separator: "\n")) }
            }
        }
        print("DOC \(document.name) [\(session)] letters \(writer.lettersInsideAWord) with nothing up \(writer.lettersWithNothingUp)")
        if ProcessInfo.processInfo.environment["COTABBY_DOCUMENT"] != nil { print("NOTHING UP AT \(writer.placesWithNothingUp)") }
        writer.stop()
    }

    func test_everyReadOfAReplyToACutQuote_isTheTextTyped() async throws {
        for session in [Session.quotedReply, .cutQuoteReply] {
            // #given a reply to a message, a long one the app cuts to two lines, in an app that is not late
            let writer = try makeWriter(session: session)
            await writer.clickAtTheEnd()

            // #when words are typed, with a slip among them, and the writer stops
            for typed in ["would", "would it be posible", "to ", "remove this"] {
                await writer.type(typed == "would it be posible" ? " it be posible " : typed)
                await writer.settle()

                // #then the field reads as what the keys left, with nothing behind the caret
                let context = try XCTUnwrap(writer.field.snapshot.context)
                XCTAssertTrue(context.precedingText.hasSuffix(writer.field.text), "\(session): \(context.precedingText.suffix(30))")
                XCTAssertEqual(context.trailingText, "", "\(session)")
            }
            XCTAssertEqual(writer.field.text, "Would it be possible to remove this", "\(session)")
        }
    }

    func test_slipInAQuoteTheAppDrewFromTheTypedMark_isFixed() async throws {
        // #given a chat box that draws `> ` as a quote and drops the `>`, so the keys hold a
        // character the field never will
        let writer = try makeWriter(session: .slowApp)
        writer.field.habits = [.drawsQuotes, .trailingLineBreak]

        // #when a quoted line with a slip in it is typed in one go
        await writer.type("> the numbers look rihgt to me ")
        await writer.settle()

        // #then the slip is fixed like one in any other line
        XCTAssertEqual(writer.field.text, " The numbers look right to me ", writer.field.trail.joined(separator: "\n"))
    }

    func test_appCorrectsAnEarlierWordWhileTheWriterTypesOn_theNextTabStillTypesItsWord() async throws {
        for session in [Session.steady, .slowApp] {
            // #given a chat app with its own autocorrect, and a word begun behind one it is about to change
            let writer = try makeWriter(session: session)
            await writer.clickAtTheEnd()
            await writer.type("It came form them so we shou")

            // #when the app changes that word after the last key, and Tab is pressed a second later
            writer.field.correct("form", to: "from")
            try await Task.sleep(for: .seconds(1))
            let ringed = try XCTUnwrap(writer.strip.words.first, "\(session): no strip")
            await writer.tab()
            await writer.settle()

            // #then the ringed word is typed, and the app's correction stands
            XCTAssertEqual(writer.field.text, "It came from them so we \(ringed) ", "\(session)")
        }
    }

    func test_messageTypedWhileTheLastOneIsBeingSent_andItsFirstLettersLost_isHelpedLikeAnyOther() async throws {
        // Which letters are lost, and whether a read came in between, is a matter of milliseconds.
        let withLoss = await withTaskGroup(of: Bool.self) { group in
            for milliseconds in stride(from: 0, to: 80, by: 10) {
                group.addTask { @MainActor in await self.sendAndTypeOn(after: .milliseconds(milliseconds)) }
            }
            return await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }
        XCTAssertGreaterThanOrEqual(withLoss, 3, "the app lost nothing, so nothing was tested")
    }

    /// Whether the app lost the start of the second message.
    private func sendAndTypeOn(after pause: Duration) async -> Bool {
        // #given a chat box with a draft in it, so nobody has seen where its caret is when it is empty,
        // in an app that takes a moment to send
        guard let writer = try? makeWriter(session: .fast) else {
            XCTFail("no writer")
            return false
        }
        writer.field.habits = [.losesKeysWhileSending]
        writer.field.set(before: "see you", after: "")
        await writer.clickAtTheEnd()
        await writer.type(" soon")
        await writer.settle()

        // #when it is sent, and the next one typed without a pause: the app never sees its first letters
        await writer.sendAtOnce()
        try? await Task.sleep(for: pause)
        await writer.type("yes sure and we shoud look at teh rep")

        // #then its slips are fixed, and the strip is up for the word being typed
        XCTAssertTrue(writer.field.text.hasSuffix(" and we should look at the rep"), "after \(pause): …\(writer.field.text)")
        XCTAssertTrue(writer.strip.isUp, "after \(pause): no strip in the message after a sent one")
        return !writer.field.text.lowercased().hasPrefix("yes")
    }

    /// Pages of text pasted into a chat box, the way a long log or a whole document goes in.
    private static func pastedPages(characters: Int) -> String {
        let subjects = ["The build", "Our nightly job", "The cache layer", "This report", "The new parser", "The import step"]
        let verbs = ["finished later than usual", "needs another review", "handles larger files now", "was moved to the new queue"]
        let ends = ["before the weekend.", "after the last change.", "on the older machines.", "during the morning run."]
        var lines: [String] = []
        var index = 0
        while lines.reduce(0, { $0 + $1.count + 1 }) < characters {
            let sentences = (0..<5).map { step in
                let mix = index * 7 + step * 3
                return "\(subjects[mix % 6]) \(verbs[(mix / 3) % 4]) \(ends[(mix / 5) % 4])"
            }
            lines.append(sentences.joined(separator: " "))
            index += 1
        }
        return lines.joined(separator: "\n")
    }

    private static let pastedCode = (0..<600).map { step in
        "def step_\(step)(rows, limit=\(step % 50)):\n    kept = [r for r in rows if r.size < limit]\n    return kept\n"
    }.joined(separator: "\n")

    private static let pastedRecords = "[" + (0..<1_500).map { "{\"id\":\($0),\"name\":\"item-\($0)\",\"ok\":\($0 % 3 == 0)}" }
        .joined(separator: ",") + "]"

    func test_slipsTypedBelowLargePastes_areFixedInEveryKindOfApp() async throws {
        for session in [Session.steady, .slowApp] {
            let pastes = [("prose", Self.pastedPages(characters: 60_000)), ("code", Self.pastedCode), ("records", Self.pastedRecords)]
            for (name, paste) in pastes {
                // #given a chat box holding a very large paste
                let writer = try makeWriter(session: session)
                writer.field.habits = [.trailingLineBreak]
                await writer.paste(paste)

                // #when a line with slips is typed under it
                let start = ProcessInfo.processInfo.systemUptime
                await writer.type("\nwe can chek it tomorow ")
                await writer.settle()
                let seconds = ProcessInfo.processInfo.systemUptime - start
                print("LARGEPASTE \(name) [\(session)] \(paste.count) chars typed line in \(Int(seconds * 1000)) ms")

                // #then the slips are fixed and the paste is untouched
                XCTAssertTrue(writer.field.text.hasPrefix(paste), "\(name) [\(session)] paste changed")
                XCTAssertTrue(
                    ["\nWe can check it tomorrow ", "\nwe can check it tomorrow "].contains { writer.field.text.hasSuffix($0) },
                    "\(name) [\(session)] got: …\(writer.field.text.suffix(40))\n\(writer.field.trail.suffix(30).joined(separator: "\n"))"
                )
                writer.stop()
            }
        }
    }

    func test_slipTypedInTheMiddleOfALargePaste_isFixedThereAndNothingElseMoves() async throws {
        // #given a chat box holding many pages, with the caret clicked into the middle
        let writer = try makeWriter(session: .slowApp)
        let (top, bottom) = (Self.pastedPages(characters: 30_000), Self.pastedPages(characters: 30_000))
        let pages = top + "\nThe middle line is here." + bottom
        await writer.paste(pages)
        let middle = try XCTUnwrap(pages.range(of: "The middle line is here.")).upperBound
        let clicked = await writer.click(after: "The middle line is here.")
        XCTAssertTrue(clicked)

        // #when a few words with a slip are typed there
        await writer.type(" we can chek it ")
        await writer.settle()

        // #then the slip is fixed in place and the rest of the paste is as it was
        // A sentence begins after the line's full stop, so the first word gets its capital.
        let fixed = String(pages[..<middle]) + " We can check it " + String(pages[middle...])
        XCTAssertEqual(writer.field.text.count, fixed.count, writer.field.trail.suffix(30).joined(separator: "\n"))
        let same = zip(writer.field.text, fixed).prefix { $0 == $1 }.count
        XCTAssertTrue(
            writer.field.text == fixed,
            "differs at \(same) of \(fixed.count): got …\(writer.field.text.dropFirst(max(0, same - 40)).prefix(90))… "
                + "want …\(fixed.dropFirst(max(0, same - 40)).prefix(90))… caret at \(writer.field.before.count)\n"
                + writer.field.trail.suffix(30).joined(separator: "\n")
        )
        writer.stop()
    }

    // MARK: - A word typed again in the middle of a sentence

    func test_wordTypedAgainMidSentence_rightStepsAlongTheStrip_andTabTypesTheWordReached() async throws {
        for session in [Session.steady, .slowApp] {
            // #given a slip in the middle of a line, cut with Option+Delete and begun again
            let writer = try makeWriter(session: session)
            await writer.paste("I think the plan can be simplfied here for now")
            _ = await writer.click(after: "simplfied")
            await writer.deleteWord()
            await writer.type("simpli")
            await writer.settle()
            XCTAssertGreaterThan(writer.strip.words.count, 2, "[\(session)]")
            let wanted = writer.strip.words[2]

            // #when the writer steps along the strip to its third word and presses Tab
            await writer.arrow(left: false, 2)
            await writer.tab()
            await writer.settle()

            // #then that word is typed where the caret was, and the rest of the line is as it was
            XCTAssertEqual(writer.field.text, "I think the plan can be \(wanted) here for now", "[\(session)]")
            writer.stop()
        }
    }

    func test_wordTypedAgainMidSentence_rightPastTheLastWord_movesTheCaret() async throws {
        // #given a word begun again in the middle of a line, with its strip up
        let writer = try makeWriter(session: .steady)
        await writer.paste("I think the plan can be simplfied here for now")
        _ = await writer.click(after: "simplfied")
        await writer.deleteWord()
        await writer.type("simpli")
        await writer.settle()
        let words = writer.strip.words.count
        XCTAssertGreaterThan(words, 1)

        // #when Right is pressed once more than the strip has words to step to
        let caret = writer.field.before.count
        await writer.arrow(left: false, words)
        await writer.settle()

        // #then the last press is the caret's: it moves, and the strip steps aside
        XCTAssertEqual(writer.field.before.count, caret + 1)
        XCTAssertFalse(writer.strip.isUp)
    }

    func test_wordTypedAgainMidSentence_tabTypesTheRingedWord_howeverTheOldOneWasTakenOut() async throws {
        let line = "please send the final verison to the team"
        for way in ["double-click", "Option+Delete", "click in front of the next word"] {
            // #given a slip in the middle of a line taken out one of three ways, and the word begun again
            let writer = try makeWriter(session: .slowApp)
            await writer.paste(way == "click in front of the next word" ? "please send the final to the team" : line)
            switch way {
            case "double-click": await writer.selectAWord(at: line.count - "son to the team".count)
            case "Option+Delete":
                _ = await writer.click(after: "verison")
                await writer.deleteWord()
            default: _ = await writer.click(after: "the final ")
            }
            await writer.type("versi")
            await writer.settle()

            // #when Tab is pressed
            await writer.tab()
            await writer.settle()

            // #then the ringed word is typed in place, with one space on either side
            XCTAssertEqual(writer.field.text, "please send the final version to the team", way)
            writer.stop()
        }
    }

    func test_documentsTypedSteadily_endAsMeant() async throws { try await typeAllDocuments(.steady) }
    func test_documentsTypedFast_endAsMeant() async throws { try await typeAllDocuments(.fast) }
    func test_documentsTypedIntoAnUnevenApp_endAsMeant() async throws { try await typeAllDocuments(.unevenApp) }
    func test_documentsTypedIntoASlowApp_endAsMeant() async throws { try await typeAllDocuments(.slowApp) }
    func test_documentsTypedAsAReplyWithAQuote_endAsMeant() async throws { try await typeAllDocuments(.quotedReply) }
    func test_documentsTypedAsAReplyToACutQuote_endAsMeant() async throws { try await typeAllDocuments(.cutQuoteReply) }
    func test_documentsTypedIntoAnAppThatFreezes_endAsMeant() async throws { try await typeAllDocuments(.freezingApp) }
}
