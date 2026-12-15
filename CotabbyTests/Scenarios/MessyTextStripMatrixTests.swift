import XCTest
@testable import Cotabby

/// The word strip in messy paragraphs: a word begun anywhere a writer begins one must get a strip,
/// whatever brackets, quotes, emoji, links or code stand around it.
///
/// The surroundings are the spelling matrix's (`SuggestionCoordinatorSpellingModelTests
/// .messySurroundings`). Each place puts the caret there with a click, as a writer going back into
/// a paragraph would, and types one letter.
extension WordPredictionControllerTests {
    enum StripPlace: CaseIterable {
        case atTheEnd, inFrontOfAWord, betweenTwoWords, insideParentheses, afterAnOpenQuote, onANewLine

        func texts(around surrounding: String) -> (before: String, after: String) {
            switch self {
            case .atTheEnd: (surrounding + " ", "")
            case .inFrontOfAWord: (surrounding + " ", "now " + surrounding)
            case .betweenTwoWords: (surrounding + " ", " " + surrounding)
            case .insideParentheses: (surrounding + " (", ") " + surrounding)
            case .afterAnOpenQuote: (surrounding + " “", "")
            case .onANewLine: (surrounding + "\n", "")
            }
        }
    }

    func test_wordBegunAnywhereInMessyText_getsAStrip() {
        // #given every messy paragraph, and every place a writer begins a word in one
        var missing: [String] = []
        for place in StripPlace.allCases {
            for surrounding in SuggestionCoordinatorSpellingModelTests.messySurroundings {
                let texts = place.texts(around: surrounding)
                // The app's dictionary knows the paragraph's English words; the harness's knows none,
                // and three unknown words in a row read as another language (`isOtherLanguage`).
                let known = Set(surrounding.lowercased().split { !$0.isLetter }.map(String.init))
                let harness = makeHarness(
                    precedingText: texts.before, trailingText: texts.after, dictionary: known.union(["today", "time", "thing"])
                )
                harness.note(texts.before)
                harness.controller.notePointerDown()

                // #when one letter of a new word is typed there
                type("t", after: texts.before, inFrontOf: texts.after, into: harness)

                if harness.panel.isHidden || harness.panel.words.first?.lowercased().hasPrefix("t") != true {
                    missing.append("\(place) [\(surrounding.prefix(28))…]: \(harness.panel.isHidden ? "hidden" : harness.panel.words.joined(separator: " "))")
                }
            }
        }

        // #then each one has a strip of words that begin with that letter
        XCTAssertEqual(missing.count, 0, "\(missing.count) of 120 missing:\n" + missing.joined(separator: "\n"))
    }

    func test_tabAnywhereInMessyText_typesTheRingedWordAndOnlyTheSpaceItNeeds() {
        // #given every messy paragraph, and every place a writer begins a word in one
        var wrong: [String] = []
        for place in StripPlace.allCases {
            for surrounding in SuggestionCoordinatorSpellingModelTests.messySurroundings {
                let texts = place.texts(around: surrounding)
                let known = Set(surrounding.lowercased().split { !$0.isLetter }.map(String.init))
                let harness = makeHarness(
                    precedingText: texts.before, trailingText: texts.after, dictionary: known.union(["today", "time", "thing"])
                )
                harness.note(texts.before)
                harness.controller.notePointerDown()
                type("t", after: texts.before, inFrontOf: texts.after, into: harness)
                guard let ringed = harness.panel.words.first, !harness.panel.isHidden else { continue }

                // #when Tab is pressed
                _ = harness.controller.observe(Self.key(48))
                flushMainQueue()

                // #then the ringed word is typed, with a space only where no space or mark follows
                let needsSpace = texts.after.isEmpty || texts.after.first == "\n" || texts.after.first?.isLetter == true
                let expected = texts.before + ringed + (needsSpace ? " " : "")
                let typed = harness.inserter.insertedChunks.joined()
                let replaced = harness.inserter.replacements.last.map { String((texts.before + "t").dropLast($0.deleteCount)) + $0.text }
                let field = replaced ?? (texts.before + "t" + typed)
                if field != expected {
                    wrong.append("\(place) [\(surrounding.prefix(24))…]: expected …\(expected.suffix(14).debugDescription) got …\(field.suffix(14).debugDescription)")
                }
            }
        }
        XCTAssertEqual(wrong.count, 0, "\(wrong.count) of 120 wrong:\n" + wrong.joined(separator: "\n"))
    }
}
