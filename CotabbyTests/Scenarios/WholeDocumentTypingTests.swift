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
        case steady, fast, slowApp, unevenApp

        var pace: Duration { self == .fast ? .milliseconds(35) : .milliseconds(70) }
        var readLag: TimeInterval { self == .slowApp ? 0.12 : 0 }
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
            }
        }
        print("DOC \(document.name) [\(session)] letters \(writer.lettersInsideAWord) with nothing up \(writer.lettersWithNothingUp)")
        if ProcessInfo.processInfo.environment["COTABBY_DOCUMENT"] != nil { print("NOTHING UP AT \(writer.placesWithNothingUp)") }
        writer.stop()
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

    func test_documentsTypedSteadily_endAsMeant() async throws { try await typeAllDocuments(.steady) }
    func test_documentsTypedFast_endAsMeant() async throws { try await typeAllDocuments(.fast) }
    func test_documentsTypedIntoAnUnevenApp_endAsMeant() async throws { try await typeAllDocuments(.unevenApp) }
    func test_documentsTypedIntoASlowApp_endAsMeant() async throws { try await typeAllDocuments(.slowApp) }
}
