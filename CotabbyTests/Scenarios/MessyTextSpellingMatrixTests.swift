import XCTest
@testable import Cotabby

/// A slip typed into a messy paragraph must be judged exactly as the same slip in a plain one.
///
/// Real text is full of brackets, quotes, emoji, links, code, bullets and the non-breaking spaces
/// browsers report. None of that is the word at the caret, so none of it may change what the
/// spelling gate decides about that word: whether it is a slip, which word it judged, and which
/// fix it puts first. The matrix crosses every surrounding with every slip at every place a writer
/// types one, and compares each answer with the plain sentence's. The second matrix types correct
/// words into the same mess and expects nothing to be offered.
extension SuggestionCoordinatorSpellingModelTests {
    static let messySurroundings = [
        "We talked about it (see the notes, page 4) and then",
        "The [draft] version {v2} was <fine> and",
        "She said “it’s done” and ‘maybe’ but",
        "Great news 🎉🎉 the build passed 👍 so",
        "Open https://example.com/docs/page?id=7 and",
        "Call get_user_id() or userService.fetch() then",
        "• first item\n• second item\nand",
        "1. Intro\n2. Body\n3. End and",
        "It costs $40.50 (about €37) — roughly — and",
        "Use **bold** and _italic_ with `code` and",
        "A well-known and/or semi-final … point; then: and",
        "The café in Zürich was naïve about it and",
        "日本語 のテキスト and some English here and",
        "Tabs\tbetween\twords and",
        "Line one\u{00A0}with a non-breaking space\u{00A0}and",
        "Joined\u{2060}by\u{2060}word joiners and",
        "UPPER CASE TEXT HERE and",
        "#tag @someone ~home ^up and",
        "x = (a + b) * [c / d] - {e % f} and",
        "Wait... really?! Yes!! Ok. and"
    ]
    static let slips = [
        ("recieve", "receive"), ("becuase", "because"), ("definately", "definitely"), ("wierd", "weird"),
        ("seperate", "separate"), ("freind", "friend"), ("untill", "until"), ("tommorow", "tomorrow"),
        ("occured", "occurred"), ("teh", "the")
    ]
    static let plainSurrounding = "We talked about it and"

    /// Where the word is typed: the text before the caret and after it, and whether the strip
    /// counted the word as a new one typed in front of other text.
    enum Place: CaseIterable {
        case atTheEnd, beforeAComma, insideParentheses, afterAnOpenQuote, inFrontOfAWord, midParagraph

        func texts(around surrounding: String, word: String) -> (before: String, after: String, newWord: Bool) {
            switch self {
            case .atTheEnd: (surrounding + " " + word + " ", "", false)
            case .beforeAComma: (surrounding + " " + word + ", ", "", false)
            case .insideParentheses: (surrounding + " (" + word + " ", "for details) " + surrounding, false)
            case .afterAnOpenQuote: (surrounding + " “" + word + " ", "", false)
            case .inFrontOfAWord: (surrounding + " " + word, "today " + surrounding, true)
            case .midParagraph: (surrounding + " " + word + " ", "then " + surrounding, false)
            }
        }
    }

    /// What a decision says, reduced to what the surroundings must not change.
    struct Verdict: Equatable, CustomStringConvertible {
        let kind: String
        let word: String
        let first: String

        init(_ decision: TypoGateDecision) {
            switch decision {
            case .proceed: (kind, word, first) = ("proceed", "", "")
            case .suppress: (kind, word, first) = ("suppress", "", "")
            case let .offerCorrection(word, fix): (kind, self.word, first) = ("offer", word, fix)
            case let .applyCorrection(word, fix): (kind, self.word, first) = ("apply", word, fix)
            case let .offerRankedCorrection(word, candidates): (kind, self.word, first) = ("ranked", word, candidates.first?.term ?? "")
            case let .offerChoices(word, candidates): (kind, self.word, first) = ("choices", word, candidates.first?.term ?? "")
            case let .offerRealWordFix(word, candidates): (kind, self.word, first) = ("realWord", word, candidates.first?.term ?? "")
            }
        }

        var description: String { "\(kind) \(word)→\(first)" }
    }

    private func verdict(_ word: String, at place: Place, in surrounding: String, rig: CoordinatorRig) -> Verdict {
        let texts = place.texts(around: surrounding, word: word)
        var settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        settings.newWordInFrontOfText = texts.newWord
        let inputs = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: texts.before, textAfter: texts.after)
        return Verdict(inputs.decide(settings: settings))
    }

    /// Every (place, surrounding, word) whose verdict differs from the plain sentence's.
    private func differences(typing words: [String], rig: CoordinatorRig) -> [String] {
        var found: [String] = []
        for place in Place.allCases {
            for word in words {
                let plain = verdict(word, at: place, in: Self.plainSurrounding, rig: rig)
                for surrounding in Self.messySurroundings {
                    let messy = verdict(word, at: place, in: surrounding, rig: rig)
                    if messy != plain {
                        found.append("\(place) [\(surrounding.prefix(24))…] \(word): plain \(plain), messy \(messy)")
                    }
                }
            }
        }
        return found
    }

    func test_slipTypedIntoMessyText_isJudgedAsInPlainText() throws {
        // #given the real spelling engine
        let rig = try makeRig(text: "")

        // #when every slip is typed at every place in every messy paragraph
        let found = differences(typing: Self.slips.map(\.0), rig: rig)

        // #then none is judged differently from the same slip in a plain sentence
        XCTAssertEqual(found.count, 0, "\(found.count) of 1200 differ:\n" + found.joined(separator: "\n"))
    }

    func test_slipTypedIntoPlainText_isOfferedOrFixed() throws {
        // #given the real spelling engine
        let rig = try makeRig(text: "")

        // #when every slip is typed at every place in the plain sentence
        var missed: [String] = []
        for place in Place.allCases where place != .inFrontOfAWord {
            for (slip, _) in Self.slips {
                let plain = verdict(slip, at: place, in: Self.plainSurrounding, rig: rig)
                if plain.word != slip { missed.append("\(place) \(slip): \(plain)") }
            }
        }

        // #then each finished one is judged as a slip, so the matrix above compares real answers
        XCTAssertEqual(missed, [])
    }

    func test_slipTypedInFrontOfAWord_isJudgedAsAtTheEndOfTheLine() throws {
        // #given the real spelling engine
        let rig = try makeRig(text: "")
        var settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)

        // #when each slip is typed straight in front of a word, and with nothing after it
        var differ: [String] = []
        for (slip, _) in Self.slips {
            let before = Self.plainSurrounding + " " + slip
            let atTheEnd = Verdict(TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: before, textAfter: "")
                .decide(settings: settings))
            settings.newWordInFrontOfText = true
            let inFront = verdict(slip, at: .inFrontOfAWord, in: Self.plainSurrounding, rig: rig)
            settings.newWordInFrontOfText = false
            if inFront != atTheEnd { differ.append("\(slip): end \(atTheEnd), in front \(inFront)") }
        }

        // #then the word after the caret changes nothing: a word still being typed is a word still being typed
        XCTAssertEqual(differ, [])
    }

    func test_slipTypedAtEveryWordBoundaryOfALongMessyParagraph_isJudgedAsInPlainText() throws {
        // #given one long paragraph made of all the messy surroundings, and the real spelling engine
        let rig = try makeRig(text: "")
        let paragraph = Self.messySurroundings.joined(separator: " ")
        let boundaries = paragraph.indices.filter { paragraph[$0] == " " }.map { paragraph.index(after: $0) }
        let settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)

        // #when each slip is typed and finished with a space at every word boundary, the rest after the caret
        var differ: [String] = []
        for (slip, _) in Self.slips {
            let plain = verdict(slip, at: .midParagraph, in: Self.plainSurrounding, rig: rig)
            for boundary in boundaries {
                let before = String(paragraph[..<boundary]) + slip + " "
                let after = String(paragraph[boundary...])
                let messy = Verdict(TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: before, textAfter: after)
                    .decide(settings: settings))
                // Fixed in one place and offered in the other is allowed: the word after the caret
                // (`teh |about`) can make a fix less sure, so it is asked instead of made.
                let bothCaught = messy.word == plain.word && messy.first == plain.first && !messy.first.isEmpty
                if !bothCaught && (messy.kind != plain.kind || messy.word != plain.word) {
                    differ.append("[…\(before.suffix(30))|\(after.prefix(16))…] plain \(plain), messy \(messy)")
                }
            }
        }

        // #then each is judged a slip of the same word, as in a plain sentence
        XCTAssertEqual(differ.count, 0, "\(differ.count) of \(Self.slips.count * boundaries.count) differ:\n" + differ.prefix(60).joined(separator: "\n"))
    }

    func test_correctWordTypedIntoMessyText_isLeftAlone() throws {
        // #given the real spelling engine and correct words
        let rig = try makeRig(text: "")
        let words = Self.slips.map(\.1)

        // #when each is typed at every place in every messy paragraph
        var touched: [String] = []
        for place in Place.allCases {
            for word in words {
                for surrounding in [Self.plainSurrounding] + Self.messySurroundings {
                    let messy = verdict(word, at: place, in: surrounding, rig: rig)
                    if messy.kind == "apply" || messy.kind == "offer" || messy.kind == "ranked" || messy.kind == "choices" {
                        touched.append("\(place) [\(surrounding.prefix(24))…] \(word): \(messy)")
                    }
                }
            }
        }

        // #then nothing is offered for a word spelled right
        XCTAssertEqual(touched.count, 0, touched.joined(separator: "\n"))
    }
}
