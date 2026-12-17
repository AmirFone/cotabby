import XCTest
@testable import Cotabby

/// Typing at the bottom of a box that holds a long pasted text: a log, JSON, code, an article.
///
/// The focus reader keeps the last few thousand characters before the caret
/// (`FocusSnapshotResolver.caretTextWindow`). Everything that looks at that text must work as it
/// does after a short sentence, so each test here types the same words after a paste and after a
/// plain line and compares the two.
enum LongPaste: String, CaseIterable {
    case json, minifiedJSON, code, log, article, markdownWithFences, list, table, stackTrace, oneLongLine

    /// The pasted text, at least `units` UTF-16 units long, ending where the writer starts to type.
    func text(units: Int) -> String {
        var text = ""
        var line = 0
        while text.utf16.count < units {
            text += block(line)
            line += 1
        }
        return text + closing
    }

    private var closing: String {
        switch self {
        case .minifiedJSON, .oneLongLine: "\n\n"
        default: "\n"
        }
    }

    private func block(_ line: Int) -> String {
        switch self {
        case .json:
            "  {\n    \"id\": \(line),\n    \"status\": \"active\",\n    \"owner\": { \"name\": \"sample\", \"role\": \"editor\" }\n  },\n"
        case .minifiedJSON:
            "{\"id\":\(line),\"status\":\"active\",\"tags\":[\"one\",\"two\"],\"owner\":{\"name\":\"sample\"}},"
        case .code:
            "def load_item_\(line)(path, limit=\(line)):\n    items = read_rows(path)\n    return [row for row in items if row.size > limit]\n\n"
        case .log:
            "2026-01-05 10:\(line % 60):07 INFO worker-\(line % 9) finished job \(line) in \(line * 3) ms (retries=0)\n"
        case .article:
            "The team looked at the plan for part \(line) and agreed on the next steps. Nobody had a better idea.\n\n"
        case .markdownWithFences:
            "## Step \(line)\n\nRun this and read the result:\n\n```\nnpm run build --part=\(line)\nconst total = items.map(i => i.size);\n```\n\n"
        case .list:
            "- item number \(line) is ready for review\n"
        case .table:
            "| \(line) | open | sample row | 2026-01-05 |\n"
        case .stackTrace:
            "    at Object.handle_\(line) (/app/src/server/router.js:\(line):17)\n"
        case .oneLongLine:
            "and then we went over part \(line) of the plan again "
        }
    }
}

extension SuggestionCoordinatorSpellingModelTests {
    /// Sizes around the window the focus reader keeps, and well past it.
    static let pasteSizes = [1_500, 4_000, 7_900, 8_300, 9_000, 9_100, 9_200, 9_300, 20_000]

    func test_slipTypedBelowALongPaste_isJudgedAsBelowAPlainLine() throws {
        // #given the real spelling engine
        let rig = try makeRig(text: "")
        let settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        func verdict(_ field: String) -> Verdict {
            let caret = NSRange(location: (field as NSString).length, length: 0)
            let read = FocusSnapshotResolver.caretTextWindow(text: field, selection: caret)
            var dependencies = rig.coordinator.spellingEngineDependencies
            dependencies.textBeginsMidField = read.beginsMidField
            return Verdict(TypoGateInputs(dependencies: dependencies, precedingText: read.precedingText, textAfter: "")
                .decide(settings: settings))
        }

        // #when every slip is typed in a sentence below every kind of paste, at every size
        var differ: [String] = []
        for (slip, _) in Self.slips {
            let sentence = "Can you look at this and tell me why we " + slip + " "
            let plain = verdict("Here is the plan.\n" + sentence)
            for paste in LongPaste.allCases {
                for units in Self.pasteSizes {
                    let messy = verdict(paste.text(units: units) + sentence)
                    if messy != plain { differ.append("\(paste.rawValue) \(units) \(slip): plain \(plain), below the paste \(messy)") }
                }
            }
        }

        // #then each is judged as it is below a plain line
        XCTAssertEqual(differ.count, 0, "\(differ.count) of \(Self.slips.count * LongPaste.allCases.count * Self.pasteSizes.count) differ:\n"
            + differ.prefix(40).joined(separator: "\n"))
    }
}

extension WordPredictionControllerTests {
    /// What the language model is asked about must not change while one word is typed: its answer
    /// is worked out once per word, and a changed text throws away all the model has read.
    func test_paragraphTypedBelowALongPaste_asksTheLanguageModelOncePerWord() {
        // #given every kind of paste, at sizes around the window and past it
        let paragraph = String(repeating: "Can you look at this and tell me what we should change first tomorrow ", count: 4)
        let words = paragraph.split(separator: " ").count
        var asked: [String] = []
        for paste in LongPaste.allCases {
            for units in SuggestionCoordinatorSpellingModelTests.pasteSizes {
                let start = paste.text(units: units)
                // #when a paragraph is typed below it, one letter at a time
                var texts: Set<String> = []
                for typed in 0..<paragraph.count {
                    let field = start + paragraph.prefix(typed)
                    let caret = NSRange(location: (field as NSString).length, length: 0)
                    let read = FocusSnapshotResolver.caretTextWindow(text: field, selection: caret).precedingText
                    if let key = LanguageModelContext.make(textBefore: read)?.key { texts.insert(key.text) }
                }
                // The window's beginning may move on once in a paragraph, in the middle of a word.
                if texts.count > words + 1 { asked.append("\(paste.rawValue) \(units): \(texts.count) texts for \(words) words") }
            }
        }

        // #then the model is asked once per word
        XCTAssertEqual(asked.count, 0, "\(asked.count) pastes:\n" + asked.prefix(40).joined(separator: "\n"))
    }

    /// The strip below a paste offers what it offers below a plain line.
    func test_wordTypedBelowALongPaste_getsTheStripOfAPlainLine() {
        let words: Set<String> = ["today", "time", "thing", "can", "you", "look", "at", "the", "plan", "here", "is"]
        func strip(_ field: String) -> String {
            let read = { (text: String) in
                FocusSnapshotResolver.caretTextWindow(
                    text: text, selection: NSRange(location: (text as NSString).length, length: 0)
                ).precedingText
            }
            let harness = makeHarness(precedingText: read(field), dictionary: words)
            harness.note(read(field))
            _ = harness.controller.observe(Self.typed("t", keyCode: 0))
            harness.focus.setPrecedingText(read(field + "t"))
            harness.note(read(field + "t"))
            flushMainQueue()
            return harness.panel.isHidden ? "hidden" : harness.panel.words.joined(separator: " ")
        }
        let plain = strip("Here is the plan.\nCan you look at ")
        var differ: [String] = []
        for paste in LongPaste.allCases {
            for units in SuggestionCoordinatorSpellingModelTests.pasteSizes {
                let below = strip(paste.text(units: units) + "Can you look at ")
                if below != plain { differ.append("\(paste.rawValue) \(units): plain [\(plain)], below the paste [\(below)]") }
            }
        }
        XCTAssertEqual(differ.count, 0, "\(differ.count) differ:\n" + differ.prefix(40).joined(separator: "\n"))
    }
}
