import XCTest
@testable import Cotabby

/// Pins the predictor's reading of the text (sentence start, names, partial words), its backoff
/// scoring, and when Return is allowed to pick, against a tiny hand-built n-gram table.
final class NextWordPredictorTests: XCTestCase {
    private let model = NextWordModelFixture.make([
        "": (1000, [("the", 300), ("i", 200), ("to", 150), ("go", 50), ("good", 40)]),
        "<s>": (500, [("i", 200), ("the", 100), ("we", 50)]),
        "want": (100, [("to", 80), ("a", 10), ("it", 5)]),
        "i want": (60, [("to", 50), ("you", 6)]),
        "<s> i want": (40, [("to", 30), ("it", 6)]),
        "want to": (90, [("go", 40), ("be", 20), ("get", 15), ("give", 5)]),
        "i want to": (50, [("be", 20), ("go", 18), ("see", 5)]),
        "told <name>": (20, [("that", 12), ("about", 4)]),
        "don't": (50, [("know", 30), ("want", 10)]),
        "at the": (100, [("a", 50), ("restaurant", 30)]),
        "go to": (100, [("work", 50), ("bank", 45)]),
    ])

    private func sources(
        completions: [String] = ["going", "gone", "great"],
        personal: [String: [String: Int]] = [:],
        fuzzyCompletions: [String] = [],
        languageModel: LanguageModelScores? = nil
    ) -> NextWordPredictor.Sources {
        NextWordPredictor.Sources(
            model: model,
            completions: { prefix, limit in Array(completions.filter { $0.hasPrefix(prefix) }.prefix(limit)) },
            personal: { context in
                personal[context.joined(separator: " ")].map { ($0.values.reduce(0, +), $0) }
            },
            fuzzyCompletions: { _, limit in Array(fuzzyCompletions.prefix(limit)) },
            languageModel: { _ in languageModel }
        )
    }

    // MARK: - Two-word preview (silent trial)

    func test_preview_isTheTablesLikeliestWordAfterTheTabWord() {
        // #when the preview is asked for after `to` in `I want`
        let preview = NextWordPredictor.preview(after: "to", sentence: "I want", sources: sources())

        // #then it is the table's first word there, with its share, and no own count yet
        XCTAssertEqual(preview?.word, "be")
        XCTAssertEqual(preview?.own, 0)
        XCTAssertGreaterThan(preview?.share ?? 0, 0)
        XCTAssertLessThan(preview?.share ?? 1, 1)
    }

    func test_preview_countsWhatTheWriterTypedAfterTheTabWord() {
        // #given a writer who has typed `be` after `to` seven times
        let preview = NextWordPredictor.preview(after: "to", sentence: "I want", sources: sources(personal: ["to": ["be": 7]]))

        // #then that count comes with it
        XCTAssertEqual(preview?.word, "be")
        XCTAssertEqual(preview?.own, 7)
    }

    func test_preview_isNothing_atASentenceStart_orAfterAWordWithAMark() {
        // #then the first word of a sentence and a word with a comma on it get none
        XCTAssertNil(NextWordPredictor.preview(after: "I", sentence: "", sources: sources()))
        XCTAssertNil(NextWordPredictor.preview(after: "to,", sentence: "I want", sources: sources()))
    }

    func test_preview_neverOffersAWordTheWriterSaidNeverToSuggest() {
        // #given `be` never to be suggested
        var sources = sources()
        sources.isNeverSuggested = { $0 == "be" }

        // #then the next word takes its place
        XCTAssertEqual(NextWordPredictor.preview(after: "to", sentence: "I want", sources: sources)?.word, "go")
    }

    // MARK: - Recent words

    private func withRecent(_ recent: String?, common: Set<String> = ["the", "that"]) -> NextWordPredictor.Sources {
        var sources = sources()
        sources.recentWords = { _ in recent.map { [$0] } ?? [] }
        sources.isCommonWord = { common.contains($0) }
        return sources
    }

    func test_recentWord_takesTheTabSlot() {
        // #given a strip led by another word and a recent word for the same letters

        // #when the recent word is put first
        let words = NextWordPredictor.withRecentWordFirst(
            ["invite", "involved", "inventory"], prefix: "inv", written: nil, sources: withRecent("inventory")
        )

        // #then it leads, once, and the rest keep their order
        XCTAssertEqual(words, ["inventory", "invite", "involved"])
    }

    func test_recentWord_leavesACommonWordInTheTabSlot() {
        // #given a strip led by one of the most common words

        // #when a recent word fits the letters too
        let words = NextWordPredictor.withRecentWordFirst(
            ["that", "thanks"], prefix: "tha", written: nil, sources: withRecent("thanksgiving")
        )

        // #then the common word keeps the slot
        XCTAssertEqual(words, ["that", "thanks"])
    }

    func test_recentWord_leavesAnotherFormOfItInTheTabSlot() {
        // #given a strip led by a form of the recent word, either way round
        for (lead, recent) in [("records", "record"), ("correct", "correction")] {
            // #when the recent word is offered
            let words = NextWordPredictor.withRecentWordFirst(
                [lead, "recall"], prefix: String(lead.prefix(3)), written: nil, sources: withRecent(recent)
            )

            // #then the model's form stays first: it read the sentence
            XCTAssertEqual(words.first, lead)
        }
    }

    func test_recentWord_fillsAnEmptyStrip() {
        // #given no word from the model or the table

        // #when a recent word fits
        let words = NextWordPredictor.withRecentWordFirst([], prefix: "inv", written: nil, sources: withRecent("inventory"))

        // #then the strip offers it
        XCTAssertEqual(words, ["inventory"])
    }

    func test_recentWord_isNotTheWordJustWritten() {
        // #given the recent word is the one just written

        // #when the strip is ordered
        let words = NextWordPredictor.withRecentWordFirst(["going"], prefix: "inv", written: "inventory", sources: withRecent("inventory"))

        // #then it is not offered again
        XCTAssertEqual(words, ["going"])
    }

    func test_recentWord_leavesAnotherTenseOfTheSameVerbInTheSlot() {
        // #given `walked` typed a sentence ago, and a strip that leads with `walking`
        let words = NextWordPredictor.withRecentWordFirst(
            ["walking", "walks", "walked"], prefix: "walk", written: nil, sources: withRecent("walked")
        )

        // #then the model's tense keeps the Tab slot
        XCTAssertEqual(words.first, "walking")
    }

    func test_isAnotherForm_takesSharedStemsWithEndings_butNotWordsThatOnlyStartAlike() {
        // #then endings on one stem are forms, a shared start is not
        XCTAssertTrue(NextWordPredictor.isAnotherForm("walked", "walking"))
        XCTAssertTrue(NextWordPredictor.isAnotherForm("studied", "study"))
        XCTAssertTrue(NextWordPredictor.isAnotherForm("records", "record"))
        XCTAssertFalse(NextWordPredictor.isAnotherForm("invite", "inventory"))
        XCTAssertFalse(NextWordPredictor.isAnotherForm("plan", "place"))
    }

    func test_isAnotherForm_takesAnEndingAfterADoubledLetterOrAFinalE() {
        // #then a longer word whose extra letters are an ending, so spelled, is a form
        XCTAssertTrue(NextWordPredictor.isAnotherForm("plan", "planned"))
        XCTAssertTrue(NextWordPredictor.isAnotherForm("maker", "make"))
        XCTAssertTrue(NextWordPredictor.isAnotherForm("studying", "studied"))
    }

    func test_isAnotherForm_aLongerWordThatOnlyStartsWithTheOther_isNot() {
        // #then extra letters that are no ending make another word
        XCTAssertFalse(NextWordPredictor.isAnotherForm("invent", "inventory"))
        XCTAssertFalse(NextWordPredictor.isAnotherForm("art", "article"))
    }

    func test_neverSuggestedWord_leavesTheStrip_fromAnyList() {
        // #given a strip holding a word the writer said never to suggest, which is also recent
        var sources = withRecent("inventory")
        sources.isNeverSuggested = { $0 == "inventory" }

        // #when the strip is ordered
        let words = NextWordPredictor.withRecentWordFirst(["invite", "inventory"], prefix: "inv", written: nil, sources: sources)

        // #then it is gone
        XCTAssertEqual(words, ["invite"])
    }

    func test_predict_withARecentWord_leadsTheStrip() {
        // #given the table prefers another word for these letters
        var recentSources = withRecent("greenhouse")
        recentSources.recentWords = { $0 == "gre" ? ["greenhouse"] : [] }

        // #when the letters are typed
        let prediction = NextWordPredictor.predict(textBefore: "I want to gre", sources: recentSources)

        // #then the recent word is the Tab word
        XCTAssertEqual(prediction?.words.first, "greenhouse")
    }

    // MARK: - The word this writer meant by a slipped start

    private func meaning(_ meant: String, byStart start: String) -> NextWordPredictor.Sources {
        var sources = sources()
        sources.wordMeantByStart = { $0.hasPrefix(start) ? meant : nil }
        return sources
    }

    func test_wordMeantBySlippedStart_leads_whenNothingShownBeginsWithTheLetters() {
        // #given letters no shown word begins with, which the writer's past slips of a word began with
        let sources = meaning("physical", byStart: "fis")

        // #when the strip is ordered
        let words = NextWordPredictor.withWordMeantByTheseLetters(["visible", "visit"], prefix: "fisi", written: nil, sources: sources)

        // #then the word they meant by them before is the Tab word
        XCTAssertEqual(words, ["physical", "visible", "visit"])
    }

    func test_wordMeantBySlippedStart_goesSecond_whenAShownWordBeginsWithTheLetters() {
        // #given letters that also begin a word the strip shows
        let sources = meaning("physical", byStart: "fis")

        // #when the strip is ordered
        let words = NextWordPredictor.withWordMeantByTheseLetters(
            ["fish", "fiscal", "fist", "fishing", "fisher"], prefix: "fis", written: nil, sources: sources
        )

        // #then the Tab word stays, the word meant is one key away, and the strip keeps five
        XCTAssertEqual(words, ["fish", "physical", "fiscal", "fist", "fishing"])
    }

    func test_wordMeantBySlippedStart_alreadyShown_staysWhereItIs() {
        // #given a strip that already holds the word meant
        let sources = meaning("physical", byStart: "fis")

        // #when the strip is ordered
        let words = NextWordPredictor.withWordMeantByTheseLetters(["fish", "physical"], prefix: "fis", written: nil, sources: sources)

        // #then nothing moves
        XCTAssertEqual(words, ["fish", "physical"])
    }

    func test_wordMeantBySlippedStart_isNeverAWordTheWriterSaidNeverToSuggest_orTheWordJustWritten() {
        // #given a word meant that the writer told the strip never to offer
        var sources = meaning("physical", byStart: "fis")
        sources.isNeverSuggested = { $0 == "physical" }

        // #then the strip is left as it was, and so it is for the word just written
        XCTAssertEqual(NextWordPredictor.withWordMeantByTheseLetters(["fish"], prefix: "fis", written: nil, sources: sources), ["fish"])
        let unchanged = meaning("physical", byStart: "fis")
        let afterIt = NextWordPredictor.withWordMeantByTheseLetters(["fish"], prefix: "fis", written: "physical", sources: unchanged)
        XCTAssertEqual(afterIt, ["fish"])
    }

    func test_predict_withAWordMeantBySlippedStart_offersIt() {
        // #given a table with nothing for these letters, and the writer's past slips beginning with them
        let sources = meaning("physical", byStart: "fis")

        // #when the letters are typed
        let prediction = NextWordPredictor.predict(textBefore: "I want to fisi", sources: sources)

        // #then the strip leads with the word they meant
        XCTAssertEqual(prediction?.words.first, "physical")
    }

    private func withRecentDictionaryWord(_ recent: String) -> NextWordPredictor.Sources {
        var sources = withRecent(recent)
        sources.isDictionaryWord = { ["financial", "fine", "final", "finished"].contains($0) }
        return sources
    }

    func test_recentDictionaryWord_notInTheStrip_leavesTheTabSlotAlone() {
        // #given a recent dictionary word the model did not rank for this sentence
        let sources = withRecentDictionaryWord("financial")

        // #when the strip is ordered
        let words = NextWordPredictor.withRecentWordFirst(["fine", "finished", "final"], prefix: "fin", written: nil, sources: sources)

        // #then the model's order stands: recency alone is too weak a sign among English words
        XCTAssertEqual(words, ["fine", "finished", "final"])
    }

    func test_recentDictionaryWord_inTheStrip_takesTheTabSlot() {
        // #given a recent dictionary word the model ranked lower in the strip
        let sources = withRecentDictionaryWord("financial")

        // #when the strip is ordered
        let words = NextWordPredictor.withRecentWordFirst(["fine", "financial", "final"], prefix: "fin", written: nil, sources: sources)

        // #then it comes forward
        XCTAssertEqual(words, ["financial", "fine", "final"])
    }

    func test_recentTermTheDictionaryLacks_notInTheStrip_takesTheTabSlot() {
        // #given a recent term no dictionary has, which the model could not rank
        let sources = withRecentDictionaryWord("finops")

        // #when the strip is ordered
        let words = NextWordPredictor.withRecentWordFirst(["fine", "finished", "final"], prefix: "fin", written: nil, sources: sources)

        // #then it leads all the same: that rescue is what the list is for
        XCTAssertEqual(words.first, "finops")
    }

    private func withRecentIdentifier() -> NextWordPredictor.Sources {
        var sources = withRecent("getperson")
        sources.recentDisplay = { $0 == "getperson" ? "GetPerson" : nil }
        return sources
    }

    func test_predict_recentWordWithInnerCapitals_isShownAsWritten() {
        // #when the start of a recent identifier is typed, with the table alone
        let prediction = NextWordPredictor.predict(textBefore: "I want to GetPe", sources: withRecentIdentifier())

        // #then it is offered with its capitals, not as `Getperson`
        XCTAssertEqual(prediction?.words.first, "GetPerson")
    }

    func test_predict_withTheLanguageModel_recentWordWithInnerCapitals_isShownAsWritten() {
        // #given a language model answer that does not know the identifier
        var sources = withRecentIdentifier()
        let answer = LanguageModelFixture.scores(textBefore: "I want to GetPe", ["get": 0.5, "getting": 0.2])
        sources.languageModel = { _ in answer }

        // #when its start is typed
        let prediction = NextWordPredictor.predict(textBefore: "I want to GetPe", sources: sources)

        // #then it is offered with its capitals
        XCTAssertEqual(prediction?.words.first, "GetPerson")
    }

    // MARK: - Reading the end of a long text

    func test_lastWords_areTheSameAsSplittingTheWholeText() {
        // #given texts with every kind of spacing at the end, one of them long
        let long = String(repeating: "word ", count: 5_000) + "and the last four"
        for text in ["", " ", "one", "one two", "one  two\nthree ", "a b c d e f", long, long + "  \n"] {
            let expected = text.split(whereSeparator: { $0.isWhitespace }).suffix(4).map(String.init)

            let words = NextWordPredictor.lastWords(of: Substring(text), count: 4).map(String.init)

            XCTAssertEqual(words, expected, String(text.suffix(30)))
        }
    }

    // MARK: - Words with usual capitals

    func test_wordWithUsualCapitals_isShownTheWayItIsWritten() {
        // #given a list word that is conventionally written with capitals
        var withCapitals = sources()
        withCapitals.usualCapitals = { $0 == "go" ? "Go" : nil }

        let prediction = NextWordPredictor.predict(textBefore: "I want to g", sources: withCapitals)

        // #then it is offered that way even after a lowercase letter, and other words are untouched
        XCTAssertEqual(prediction?.words.first, "Go")
        XCTAssertTrue(prediction?.words.dropFirst().allSatisfy { $0 == $0.lowercased() } ?? false)
    }

    // MARK: - After a dot, a slash or a hyphen

    func test_wordStartedRightAfterADotOrSlash_isCompletedFromTheWordsBeforeIt() {
        // #given a word begun against a dot and against a slash, with no space
        let afterDot = NextWordPredictor.predict(textBefore: "I want.t", sources: sources())
        let afterSlash = NextWordPredictor.predict(textBefore: "I want/t", sources: sources())

        // #then the word before the mark is the context, and the dot does not start a sentence
        XCTAssertEqual(afterDot?.words.first, "to")
        XCTAssertEqual(afterSlash?.words.first, "to")
        XCTAssertEqual(afterDot?.prefix, "t")
    }

    func test_rightAfterAJoiningMark_theNextWordIsSuggested_fromTheWordBeforeIt() {
        // #given a slash, a hyphen, an underscore and a dot typed against a word, nothing after
        for mark in ["/", "-", "_", "."] {
            // #when the strip is asked
            let prediction = NextWordPredictor.predict(textBefore: "I want" + mark, sources: sources())

            // #then the word before the mark is the context, as after a space, with no capital
            XCTAssertEqual(prediction?.words.first, "to", mark)
            XCTAssertEqual(prediction?.prefix, "", mark)
        }
    }

    func test_rightAfterAnOpeningQuoteOrBracket_theNextWordIsSuggested() {
        // #given an opening bracket and an opening quote after a space
        for mark in ["(", "\"", "\u{201C}"] {
            XCTAssertEqual(NextWordPredictor.predict(textBefore: "I want " + mark, sources: sources())?.words.first, "to", mark)
        }
        // A quote or bracket against a word closes, or is code: nothing is offered there.
        XCTAssertNil(NextWordPredictor.predict(textBefore: "I want\"", sources: sources()))
        XCTAssertNil(NextWordPredictor.predict(textBefore: "I want(", sources: sources()))
    }

    func test_dotThatIsNotAJoin_offersNothing() {
        // A web address, a file name, a number, dots that trail off, a comma.
        // And an abbreviation or an initial, whose dot joins nothing.
        for text in ["see example.com.", "open notes.txt.", "it was 3.", "I want..", "I want,",
                     "I want e.g.", "ask Mr.", "I want etc.", "in the U.S."] {
            XCTAssertNil(NextWordPredictor.predict(textBefore: text, sources: sources()), text)
        }
    }

    func test_wordStartedRightAfterALongDash_isCompleted() {
        // #given a word begun against an em dash and an en dash, with no space
        for dash in ["\u{2014}", "\u{2013}"] {
            let prediction = NextWordPredictor.predict(textBefore: "I want" + dash + "t", sources: sources())

            // #then it is completed like a word after a space
            XCTAssertEqual(prediction?.words.first, "to", dash)
            XCTAssertEqual(prediction?.prefix, "t", dash)
        }
    }

    func test_rightAfterALongDash_theNextWordIsSuggested_onlyAfterAWord() {
        // A dash against a word opens the next clause; one after a number is a range (`5\u{2013}10`),
        // and one after a space gets its suggestions when the space after it is typed.
        XCTAssertEqual(NextWordPredictor.predict(textBefore: "I want\u{2014}", sources: sources())?.words.first, "to")
        XCTAssertNil(NextWordPredictor.predict(textBefore: "pages 5\u{2013}", sources: sources()))
        XCTAssertNil(NextWordPredictor.predict(textBefore: "I want \u{2014}", sources: sources()))
    }

    func test_addressesAndPaths_getNoSuggestions() {
        for text in ["see example.com/g", "open ~/Desktop/g", "mail jo@example.g", "go to src/main/g", "version v1.g", "see www.g"] {
            XCTAssertNil(NextWordPredictor.predict(textBefore: text, sources: sources()), text)
        }
    }

    // MARK: - With the language model

    func test_languageModel_putsTheRightVerbFormFirst() {
        // #given a past-tense sentence, where the table knows nothing after "Yesterday I"
        let text = "Yesterday I walk"
        let model = LanguageModelFixture.scores(textBefore: text, ["walked": 0.5, "walking": 0.04, "walks": 0.01, "walker": 0.001])

        // #when predicting with the model's answer
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))

        // #then the past form comes before the other forms
        XCTAssertEqual(prediction?.words, ["walked", "walking", "walks", "walker"])
    }

    func test_languageModel_offersANameTheTextAlreadyUsed_withItsCapital() {
        // #given a name no dictionary has, which the model found in the text and expects again
        let text = "I want Priyanka to go. I want to pri"
        let model = LanguageModelFixture.scores(
            textBefore: text, ["prior": 0.02, "price": 0.01], textWords: [("Priyanka", 0.3)]
        )

        // #when predicting with lowercase letters typed
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))

        // #then the name comes first, written as the writer wrote it
        XCTAssertEqual(prediction?.words, ["Priyanka", "prior", "price"])
    }

    func test_languageModel_textWordThatDoesNotFitTheLetters_isNotOffered() {
        let text = "I want Priyanka to go. I want to pro"
        let model = LanguageModelFixture.scores(textBefore: text, ["problem": 0.02], textWords: [("Priyanka", 0.3)])

        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))

        XCTAssertEqual(prediction?.words, ["problem"])
    }

    func test_languageModel_dictionaryWordTheWriterCapitalizes_isShownCapitalized() {
        // #given a dictionary word the text uses as a name (no probability of its own: the lexicon has it)
        let text = "I want Lantern to go to Lantern. I want the lan"
        let model = LanguageModelFixture.scores(
            textBefore: text, ["lantern": 0.2, "land": 0.05], textWords: [("Lantern", nil)]
        )

        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))

        XCTAssertEqual(prediction?.words, ["Lantern", "land"])
    }

    func test_americanSpelling_offersOneWordOnce_inTheAmericanSpelling() {
        // #given a model that finds the British spelling likelier than the American one
        let text = "I want to go trav"
        let model = LanguageModelFixture.scores(textBefore: text, ["travelling": 0.3, "traveling": 0.2, "travel": 0.1])
        var sources = sources(languageModel: model)
        sources.americanSpellings = AmericanSpellings(contents: "travelling traveling")

        // #when predicting for a writer who spells the American way
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources)

        // #then the word is offered once, first, in that spelling
        XCTAssertEqual(prediction?.words, ["traveling", "travel"])
    }

    func test_languageModel_ordersByLikelihoodNotByKeysSaved() {
        // #given "I want to ", where the table alone would put the longer word forward
        let text = "I want to "
        let model = LanguageModelFixture.scores(textBefore: text, ["go": 0.4, "be": 0.3, "understand": 0.05])

        // #when predicting with the model's answer
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))

        // #then the likeliest word is first, short as it is
        XCTAssertEqual(prediction?.words.first, "go")
    }

    func test_languageModel_exactCompletionBeatsAFarLikelierNearMiss() {
        // #given the letters "withou", and "with" (a near miss of them) twenty times likelier
        let text = "I left withou"
        let model = LanguageModelFixture.scores(textBefore: text, ["without": 0.02, "with": 0.4, "within": 0.01])

        // #when predicting, with "with" and "within" offered as forgiven slips
        let prediction = NextWordPredictor.predict(
            textBefore: text, sources: sources(fuzzyCompletions: ["with", "within"], languageModel: model)
        )

        // #then the word the letters spell is first, and the shorter word is not offered at all
        XCTAssertEqual(prediction?.words.first, "without")
        XCTAssertEqual(prediction?.words.contains("with"), false)
    }

    func test_wordJustWritten_isNotOfferedAgainAsTheNextWord() {
        // #given a model that likes to repeat the word before the caret, after a space and after a slash
        for text in ["I want to go ", "I want to go/"] {
            let model = LanguageModelFixture.scores(textBefore: text, ["be": 0.3, "go": 0.25, "see": 0.1])

            // #when predicting the next word
            let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))

            // #then the word just written is left out and the others stand
            XCTAssertEqual(prediction?.words.contains("go"), false, text)
            XCTAssertEqual(prediction?.words.isEmpty, false, text)
        }
    }

    func test_wordJustWritten_isStillCompletedWhileItsLettersAreTyped() {
        // #given the same word being typed a second time
        let text = "I want to go to g"
        let model = LanguageModelFixture.scores(textBefore: text, ["go": 0.4, "great": 0.2])

        // #then it is offered: only the moment before any letter leaves it out
        XCTAssertEqual(NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))?.words.first, "go")
    }

    func test_wordJustWritten_rankedInTheTopFive_isCutBeforeTheListIsShortened() {
        // #given seven candidates, with "had" ranked second among them
        let text = "We had "
        let model = LanguageModelFixture.scores(textBefore: text, [
            "be": 0.25, "had": 0.2, "see": 0.15, "make": 0.1, "take": 0.08, "get": 0.07, "find": 0.06,
        ])

        // #when predicting after the word "had"
        let words = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))?.words ?? []

        // #then the strip still shows five words, none of them "had"
        XCTAssertEqual(words.count, NextWordPredictor.maximumWords)
        XCTAssertFalse(words.contains("had"))
    }

    func test_wordJustWritten_inAnotherCaseOrBeforePunctuation_isStillLeftOut() {
        // #given the same word written in capitals, capitalized, and followed by a comma
        for text in ["We HAD ", "We Had ", "We had, "] {
            let model = LanguageModelFixture.scores(textBefore: text, [
                "be": 0.25, "had": 0.2, "see": 0.15, "make": 0.1, "take": 0.08, "get": 0.07, "find": 0.06,
            ])

            // #when predicting
            let words = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))?.words ?? []

            // #then it is left out whatever its case, and the list is still full
            XCTAssertFalse(words.contains { $0.lowercased() == "had" }, text)
            XCTAssertEqual(words.count, NextWordPredictor.maximumWords, text)
        }
    }

    func test_wordJustWritten_insideAWord_isNotLeftOutOfTheList() {
        // #given "We had ha", where the writer has typed letters of a new word
        let text = "We had ha"
        let model = LanguageModelFixture.scores(textBefore: text, [
            "had": 0.3, "hat": 0.1, "hay": 0.05, "hand": 0.05, "happy": 0.04, "harm": 0.03, "half": 0.02,
        ])

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(languageModel: model))

        // #then "had" is still offered, and the list is full
        XCTAssertEqual(prediction?.prefix, "ha")
        XCTAssertEqual(prediction?.words.contains("had"), true)
        XCTAssertEqual(prediction?.words.count, NextWordPredictor.maximumWords)
    }

    func test_languageModel_nearMissLeads_evenWhenManyWordsStartWithTheSlippedLetters() {
        // #given `hab` typed for `have`: plenty of words start with those letters, all unlikely here
        let text = "we hab"
        let model = LanguageModelFixture.scores(textBefore: text, [
            "have": 0.3, "habitat": 0.00001, "habits": 0.00001, "habit": 0.00002, "habitats": 0.000005, "habitual": 0.000004,
        ])
        var sources = sources(completions: ["habitat", "habits", "habit", "habitats", "habitual"], languageModel: model)
        // The forgiven-starts list is full of the exact matches, as it is for any common start.
        sources.fuzzyCompletions = { _, _ in ["habitat", "habits", "habit", "habitats", "habitual"] }
        sources.nearMisses = { _, _ in ["have", "had", "has"] }

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources)

        // #then the word meant leads, and the words the letters do spell are still there
        XCTAssertEqual(prediction?.words.first, "have")
        XCTAssertEqual(prediction?.words.contains("habit"), true)
    }

    func test_languageModel_nearMissDoesNotLead_whenTheLettersSpellALikelyWord() {
        // #given `ses` typed for `session`, where `see` is a slip away and far commoner
        let text = "join the ses"
        let model = LanguageModelFixture.scores(textBefore: text, ["session": 0.05, "sessions": 0.01, "see": 0.4, "set": 0.2])
        var sources = sources(completions: ["session", "sessions"], languageModel: model)
        sources.nearMisses = { _, _ in ["see", "set"] }

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources)

        // #then the word being typed stays first
        XCTAssertEqual(prediction?.words.first, "session")
    }

    func test_withoutTheLanguageModel_nearMissesAreNotAskedFor() {
        // #given the table alone, where nothing balances a slip against a likelier word
        var asked = false
        var sources = sources()
        sources.nearMisses = { _, _ in
            asked = true
            return ["see"]
        }

        // #when predicting for a word in progress
        _ = NextWordPredictor.predict(textBefore: "I want to gon", sources: sources)

        // #then the near-miss list is left alone
        XCTAssertFalse(asked)
    }

    func test_languageModel_nearMissComesFirstWhenNothingLikelyStartsWithTheLetters() {
        // #given a misspelled start, "wich", that only begins a very unlikely word
        let text = "I know wich"
        let model = LanguageModelFixture.scores(textBefore: text, ["which": 0.3, "wichita": 0.000001])

        // #when predicting, with "which" offered as a forgiven slip
        let prediction = NextWordPredictor.predict(
            textBefore: text, sources: sources(fuzzyCompletions: ["which"], languageModel: model)
        )

        // #then the word meant is first
        XCTAssertEqual(prediction?.words.first, "which")
    }

    func test_languageModel_wordItDoesNotKnow_isScoredByTheTable() {
        // #given the writer's own phrase "go to lindqvist", a name no dictionary has
        let text = "We go to "
        let model = LanguageModelFixture.scores(textBefore: text, ["work": 0.2, "bank": 0.1])
        let personal = ["go to": ["lindqvist": 40]]

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(personal: personal, languageModel: model))

        // #then the name is still offered
        XCTAssertEqual(prediction?.words.contains("lindqvist"), true)
    }

    func test_offensiveWord_isNeverOffered_withOrWithoutTheLanguageModel() {
        // #given a context where a swear word is the likeliest next word for both sources
        let table = NextWordModelFixture.make(["": (100, [("shit", 60), ("ship", 30), ("shin", 5)])])
        let text = "Oh sh"
        let model = LanguageModelFixture.scores(textBefore: text, ["shit": 0.6, "ship": 0.2, "shin": 0.01])
        func predict(_ languageModel: LanguageModelScores?) -> [String]? {
            NextWordPredictor.predict(textBefore: text, sources: NextWordPredictor.Sources(
                model: table,
                completions: { _, _ in ["shit", "ship"] },
                personal: { _ in nil },
                languageModel: { _ in languageModel }
            ))?.words
        }

        // #then neither list contains it
        XCTAssertEqual(predict(nil), ["ship", "shin"])
        XCTAssertEqual(predict(model), ["ship", "shin"])
    }

    func test_afterSpace_prefersTheLongestKnownContext() {
        // #given "I want to " where the full context favors "be" over the shorter context's "go"
        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: "I want to ", sources: sources())

        // #then the three-word context wins
        XCTAssertEqual(prediction?.words.first, "be")
        XCTAssertEqual(prediction?.prefix, "")
    }

    func test_partialWord_filtersToCompletionsAndFillsFromTheDictionary() {
        let prediction = NextWordPredictor.predict(textBefore: "I want to g", sources: sources())

        XCTAssertEqual(prediction?.words, ["go", "get", "give", "good", "going"])
        XCTAssertEqual(prediction?.prefix, "g")
    }

    func test_sentenceStart_capitalizesAndIIsAlwaysUppercase() {
        let prediction = NextWordPredictor.predict(textBefore: "Done. ", sources: sources())

        XCTAssertEqual(Set(prediction?.words.prefix(2) ?? []), ["I", "The"])
    }

    func test_capitalizedWordMidSentence_isReadAsAName() {
        let prediction = NextWordPredictor.predict(textBefore: "We told Sam ", sources: sources())

        XCTAssertEqual(prediction?.words.first, "that")
    }

    func test_typedWholeWord_isOfferedBack_amongItsLongerWords() {
        // #given letters that already spell a dictionary word, and a longer word they start
        let text = "I want to go"
        var known = sources()
        known.generalCount = { ["go", "going"].contains($0) ? 1 : 0 }

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: known)

        // #then the word typed is listed too, so the writer sees it is spelled right
        XCTAssertTrue(prediction?.words.contains("go") ?? false)
        XCTAssertTrue(prediction?.words.contains("going") ?? false)
    }

    func test_typedWordOnlyTheTableHas_isNotOfferedBack() {
        // #given letters the n-gram table counted but no dictionary holds
        let text = "I want to go"

        // #when predicting with no dictionary saying it is a word
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

        // #then it is not shown back
        XCTAssertFalse(prediction?.words.contains("go") ?? true)
    }

    func test_typedLettersThatAreNoWord_areNotOfferedBack() {
        // #given letters no list has as a word
        let text = "I want to goo"

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources(completions: ["good", "goose"]))

        // #then only the words they start are listed
        XCTAssertEqual(prediction?.words, ["good", "goose"])
    }

    func test_languageModel_ranksTheTypedWordAmongItsOtherForms() {
        // #given a present-tense sentence with the base form typed in full
        let text = "Every day I need"
        let model = LanguageModelFixture.scores(textBefore: text, ["need": 0.6, "needed": 0.05, "needs": 0.02])

        // #when predicting with the model's answer
        let prediction = NextWordPredictor.predict(
            textBefore: text, sources: sourcesKnowing(["need", "needed", "needs"], languageModel: model)
        )

        // #then the form typed leads, ahead of the forms it starts
        XCTAssertEqual(prediction?.words, ["need", "needed", "needs"])
    }

    func test_knownMisspelling_typedInFull_isNotOfferedBack() {
        // #given a certain misspelling, even where a list also holds it
        let known = sourcesKnowing(["recieve", "the"])

        // #when asking whether each would be offered back typed in full
        let misspelling = NextWordPredictor.isOfferedBack("recieve", sources: known)
        let word = NextWordPredictor.isOfferedBack("the", sources: known)

        // #then the misspelling is not shown back as if it were a word, and the word is
        XCTAssertFalse(misspelling)
        XCTAssertTrue(word)
    }

    func test_firstWordOfALineAfterAnInvisibleJoiner_isCompleted() {
        // #given a field that separates lines with a word joiner, read the way Cotabby reads it
        let text = InvisibleTextBreaks.readable("Thanks!\u{2060}I want to g", joinersEndLines: true)

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

        // #then the line reads as its own words, and the strip completes them
        XCTAssertEqual(prediction?.words.first, "go")
    }

    func test_typedWordAtTheStartOfASentence_isOfferedBackWithTheCapitalTyped() {
        // #given a capitalized word typed in full at the start of a sentence
        let model = LanguageModelFixture.scores(textBefore: "Done. Go", ["go": 0.5, "going": 0.1])

        // #when predicting
        let words = NextWordPredictor.predict(
            textBefore: "Done. Go", sources: sourcesKnowing(["go", "going"], languageModel: model)
        )?.words

        // #then it is listed as typed, capital and all
        XCTAssertEqual(words?.first, "Go")
    }

    func test_lettersWithACurledApostrophe_areCompletedWithACurledOne() {
        // #given `don’` typed in an app that curls apostrophes
        let words = NextWordPredictor.predict(textBefore: "I don’", sources: sources(completions: ["don't"]))?.words

        // #then the pick, which replaces those letters, keeps the writer's apostrophe
        XCTAssertEqual(words?.first, "don’t")
    }

    func test_pointInsideANumber_doesNotEndTheSentence() {
        // #given a version number in the middle of a sentence, and sources that note what they are asked
        var asked: [[String]] = []
        let sources = NextWordPredictor.Sources(
            model: model,
            completions: { _, _ in [] },
            personal: { context in
                asked.append(context)
                return nil
            },
            fuzzyCompletions: { _, _ in [] },
            languageModel: { _ in nil }
        )

        // #when the next word is predicted
        _ = NextWordPredictor.predict(textBefore: "We ship version 2.1 ", sources: sources)

        // #then the word before the number is still part of the context
        XCTAssertTrue(asked.contains { $0.contains("version") }, "\(asked)")
    }

    func test_lastWordsOfALongSentence_areTheSameReadFromItsEndAsFromItsStart() {
        // #given sentences of every length up to well past the part that is read first, with
        // names, numbers and contractions in them
        let words = ["we", "Sam", "don’t", "12", "going", "I", "NASA", "x", "well-known", "the"]
        for length in stride(from: 0, through: 160, by: 7) {
            let sentence = (0..<length).map { words[($0 * 7 + length) % words.count] }.joined(separator: " ") + " "

            // #then the three kept are the last three of all of them
            XCTAssertEqual(
                NextWordPredictor.lastContextTokens(of: Substring(sentence)),
                Array(NextWordPredictor.contextTokens(of: sentence).suffix(NextWordPredictor.maximumContext)),
                "length \(length)"
            )
        }
    }

    func test_typedWordWithACurlyApostrophe_isOfferedBackOnce() {
        // #given `don’t` typed with the curly apostrophe macOS substitutes
        let text = "I don’t"
        let model = LanguageModelFixture.scores(textBefore: text, ["don't": 0.5, "dont": 0.01])

        // #when predicting
        let words = NextWordPredictor.predict(textBefore: text, sources: sourcesKnowing(["don't"], languageModel: model))?.words

        // #then the word is listed once
        XCTAssertEqual(words?.filter { $0.lowercased().replacingOccurrences(of: "’", with: "'") == "don't" }.count, 1)
    }

    func test_offensiveWordTypedInFull_isNeverOfferedBack() {
        // #given a swear word a dictionary holds, typed in full
        let known = sourcesKnowing(["shit", "ship"])

        // #when asked
        let offered = NextWordPredictor.isOfferedBack("shit", sources: known)

        // #then it is not shown back
        XCTAssertFalse(offered)
    }

    func test_typedWord_isListedOnce_whenTheTableTheModelAndTheDictionaryAllHaveIt() {
        // #given "go" known to the table, the model and the dictionary at once
        let text = "I want to go"
        let model = LanguageModelFixture.scores(textBefore: text, ["go": 0.5, "good": 0.1, "going": 0.2])
        var known = NextWordPredictor.Sources(
            model: self.model, completions: { prefix, limit in Array(["go", "going", "good"].filter { $0.hasPrefix(prefix) }.prefix(limit)) },
            personal: { _ in nil }, languageModel: { _ in model }
        )
        known.generalCount = { ["go", "good", "going"].contains($0) ? 1 : 0 }

        // #when predicting
        let words = NextWordPredictor.predict(textBefore: text, sources: known)?.words ?? []

        // #then it appears exactly once
        XCTAssertEqual(words.filter { $0 == "go" }.count, 1)
        XCTAssertEqual(Set(words).count, words.count)
    }

    func test_muchLikelierLongerWord_stillLeads_overTheTypedWord() {
        // #given the typed word less than twice as likely as the longer word it starts
        let text = "We are go"
        let model = LanguageModelFixture.scores(textBefore: text, ["go": 0.4, "going": 0.3])

        // #when predicting
        let words = NextWordPredictor.predict(textBefore: text, sources: sourcesKnowing(["go", "going"], languageModel: model))?.words

        // #then the longer word leads and the typed word comes right after it
        XCTAssertEqual(Array(words?.prefix(2) ?? []), ["going", "go"])
    }

    func test_singleLetterWordTypedInFull_isOfferedBack() {
        // #given `I` typed alone at the start of a sentence
        let model = LanguageModelFixture.scores(textBefore: "Done. I", ["i": 0.5, "it": 0.2, "in": 0.1])

        // #when predicting
        let words = NextWordPredictor.predict(
            textBefore: "Done. I", sources: sourcesKnowing(["i", "it", "in"], languageModel: model)
        )?.words

        // #then it is listed, as `I`
        XCTAssertTrue(words?.contains("I") ?? false)
    }

    func test_afterBlankLinesOfJoiners_theNextLineIsCompleted() {
        // #given a Teams message with an empty line between two paragraphs
        let text = InvisibleTextBreaks.readable("Thanks all\u{2060}\u{2060}\u{2060}I want to g", joinersEndLines: true)

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

        // #then the word is completed from its own line
        XCTAssertEqual(prediction?.words.first, "go")
    }

    func test_atTheStartOfANewLineAfterAJoiner_sentenceOpenersAreOffered() {
        // #given the caret right after a joiner, nothing typed on the new line yet
        let text = InvisibleTextBreaks.readable("See you then.\u{2060}", joinersEndLines: true)

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

        // #then the strip offers words for a new sentence, capitalized
        XCTAssertEqual(prediction?.prefix, "")
        XCTAssertTrue(prediction?.words.contains("I") ?? false)
    }

    func test_contractionTypedWithoutItsApostrophe_isNotOfferedBack_evenWhereADictionaryListsIt() {
        // #given `wont`, which the web-counted dictionary lists, and the model preferring it
        let text = "I wont"
        let model = LanguageModelFixture.scores(textBefore: text, ["wont": 0.6, "won't": 0.3, "wonton": 0.01])
        let known = sourcesKnowing(["wont", "won't", "wonton"], languageModel: model)

        // #when predicting
        let words = NextWordPredictor.predict(textBefore: text, sources: known)?.words ?? []

        // #then the slip is never shown back as a word, so Tab cannot keep it
        XCTAssertFalse(NextWordPredictor.isOfferedBack("wont", sources: known))
        XCTAssertFalse(words.contains("wont"))
        XCTAssertTrue(NextWordPredictor.isOfferedBack("its", sources: sourcesKnowing(["its"])), "a real word stays offered")
    }

    func test_contractionWithoutItsApostrophe_isNoSuggestion_whileTheWordIsTyped() {
        // #given `won` typed, which `wont` and `won't` both begin with, and the model preferring the slip
        let text = "And it won"
        let model = LanguageModelFixture.scores(textBefore: text, ["wont": 0.6, "won't": 0.3, "won": 0.05])
        let known = sourcesKnowing(["wont", "won't", "won"], languageModel: model)

        // #when predicting
        let words = NextWordPredictor.predict(textBefore: text, sources: known)?.words ?? []

        // #then Tab types the word and never the slip
        XCTAssertEqual(words.first, "won't")
        XCTAssertFalse(words.contains("wont"))
    }

    func test_typedWordTheTextCapitalizesAsAName_isStillShownAsTyped() {
        // #given a text whose model answer spells `Will` as a name, and `will` typed in full
        let text = "I want to go. I will"
        let model = LanguageModelFixture.scores(
            textBefore: text, ["will": 0.6, "willing": 0.05], textWords: [(display: "Will", probability: 0.2)]
        )

        // #when predicting
        let words = NextWordPredictor.predict(textBefore: text, sources: sourcesKnowing(["will", "willing"], languageModel: model))?.words

        // #then the typed word is listed as typed, so its pick types only the space
        XCTAssertEqual(words?.first, "will")
    }

    func test_typedWordInCapitals_isShownInCapitals() {
        let model = LanguageModelFixture.scores(textBefore: "Please do it NOW", ["now": 0.6, "nowhere": 0.05])

        let words = NextWordPredictor.predict(
            textBefore: "Please do it NOW", sources: sourcesKnowing(["now", "nowhere"], languageModel: model)
        )?.words

        XCTAssertEqual(words?.first, "NOW")
    }

    func test_wordOnTheWritersList_typedInFull_isOfferedBack_thoughNoDictionaryHasIt() {
        // #given a term only the writer's list holds
        var known = sourcesKnowing([])
        known.isListedWord = { $0 == "kubectl" }

        // #then it is offered back like a dictionary word
        XCTAssertTrue(NextWordPredictor.isOfferedBack("kubectl", sources: known))
    }

    func test_joinersOutsideTeams_readAsSpaces_andStartNoSentence() {
        // #given a web editor's run of joiners where bold text ended, mid-sentence
        let text = InvisibleTextBreaks.readable("I want to\u{2060}\u{2060}\u{2060}\u{2060}\u{2060}\u{2060}\u{2060}", joinersEndLines: false)

        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

        // #then the sentence goes on: the same words as after `want to` and a space, in lowercase
        let plain = NextWordPredictor.predict(textBefore: "I want to ", sources: sources())
        XCTAssertEqual(prediction?.words, plain?.words)
        XCTAssertEqual(prediction?.words.first, "be")
    }

    func test_wordBegunRightAfterAnUnderscore_isCompleted_asAfterAHyphen() {
        // #given `my_g`, a name joined by an underscore, with letters typed after it
        let underscore = NextWordPredictor.predict(textBefore: "I want to_g", sources: sources())
        let hyphen = NextWordPredictor.predict(textBefore: "I want to-g", sources: sources())

        // #then it is completed just as after a hyphen
        XCTAssertEqual(underscore?.prefix, "g")
        XCTAssertEqual(underscore?.words, hyphen?.words)
        XCTAssertFalse(underscore?.words.isEmpty ?? true)
    }

    func test_rightAfterAnUnderscore_theNextWordIsSuggested() {
        // #given an underscore just typed after a word
        let prediction = NextWordPredictor.predict(textBefore: "I want_", sources: sources())

        // #then the next word is offered, as after a hyphen
        XCTAssertEqual(prediction?.words.first, NextWordPredictor.predict(textBefore: "I want-", sources: sources())?.words.first)
        XCTAssertEqual(prediction?.prefix, "")
    }

    func test_twoSnakeCaseNames_doNotReadAsAnotherLanguage() {
        // #given two names joined by underscores among English words
        let text = "set my_name and your_name to "

        // #then the strip is not silenced as if the writer had switched language
        XCTAssertFalse(NextWordPredictor.isOtherLanguage(text, model: model, isKnownWord: { ["name", "your", "my"].contains($0) }))
    }

    private func sourcesKnowing(_ words: Set<String>, languageModel: LanguageModelScores? = nil) -> NextWordPredictor.Sources {
        var known = sources(completions: [], languageModel: languageModel)
        known.generalCount = { words.contains($0) ? 1 : 0 }
        return known
    }

    func test_noPredictionDirectlyAfterASymbolOrDigit() {
        XCTAssertNil(NextWordPredictor.predict(textBefore: "mail @jo", sources: sources()))
        XCTAssertNil(NextWordPredictor.predict(textBefore: "room 3", sources: sources()))
    }

    func test_personalPhrasesOutrankTheCorpus() {
        let prediction = NextWordPredictor.predict(
            textBefore: "I want to ",
            sources: sources(personal: ["i want to": ["ship": 8]])
        )

        XCTAssertEqual(prediction?.words.first, "ship")
    }

    func test_certainMisspellingsInTheContextReadAsTheirFix() {
        let prediction = NextWordPredictor.predict(textBefore: "I dont ", sources: sources())

        XCTAssertEqual(prediction?.words.first, "know")
    }

    func test_aPhraseUsedOnceDoesNotOutrankALongerCorpusContext() {
        let prediction = NextWordPredictor.predict(
            textBefore: "I want to ",
            sources: sources(personal: ["want to": ["the": 1]])
        )

        XCTAssertEqual(prediction?.words.first, "be")
    }

    func test_contextScore_prefersTheWordThatFitsTheSentence() {
        let go = NextWordPredictor.contextScore(of: "go", after: "I want to ", model: model)
        let good = NextWordPredictor.contextScore(of: "good", after: "I want to ", model: model)
        let unseen = NextWordPredictor.contextScore(of: "zebra", after: "I want to ", model: model)

        XCTAssertGreaterThan(go, good)
        XCTAssertEqual(unseen, 0)
    }

    func test_theWordThatSavesTheMostKeysTakesTheTabSlot() {
        // #given "a" likelier than "restaurant" but saving nothing over typing it
        // #when predicting
        let prediction = NextWordPredictor.predict(textBefore: "We ate at the ", sources: sources())

        // #then the long word comes first and the short one is still offered
        XCTAssertEqual(prediction?.words.first, "restaurant")
        XCTAssertTrue(prediction?.words.contains("a") ?? false)
    }

    func test_aHardToSpellWordWinsATieWithAnEasyOne() {
        var sources = sources()
        sources.isHardToSpell = { $0 == "bank" }

        let prediction = NextWordPredictor.predict(textBefore: "We go to ", sources: sources)

        XCTAssertEqual(prediction?.words.first, "bank")
    }

    func test_otherLanguages_hideTheStripButForeignNamesDoNot() {
        XCTAssertTrue(NextWordPredictor.isOtherLanguage("Ich habe keine Zeit für dich ", model: model))
        XCTAssertTrue(NextWordPredictor.isOtherLanguage("Привет как ", model: model))
        XCTAssertFalse(NextWordPredictor.isOtherLanguage("I want to go to Cancún ", model: model))
    }

    func test_namesWithACapitalInside_doNotReadAsAnotherLanguage() {
        // #given three function names in a chat message, and a brand
        let known: Set<String> = ["use", "for", "the", "on"]

        // #then the writer is still writing English
        XCTAssertFalse(NextWordPredictor.isOtherLanguage("use getUserName setUserId fetchOrders for the ", model: model, isKnownWord: known.contains))
        XCTAssertFalse(NextWordPredictor.isOtherLanguage("zorbling quexel iPhone ", model: model, isKnownWord: known.contains))
    }


    func test_wordStartedStraightAfterAMentionChip_isCompleted() {
        // #given letters typed right behind a mention chip, with no space between
        let prediction = NextWordPredictor.predict(textBefore: "\u{FFFC}gr", sources: sources())

        // #then the chip is where the word starts, as a space would be
        XCTAssertEqual(prediction?.prefix, "gr")
        XCTAssertEqual(prediction?.words.first, "great")
    }

    func test_lowercasePronounTypedInFull_isOfferedWithItsCapital() {
        // #given `i` typed in lowercase in the middle of a sentence
        let model = LanguageModelFixture.scores(textBefore: "and then i", ["i": 0.5, "it": 0.2, "in": 0.1])

        // #when predicting
        let words = NextWordPredictor.predict(
            textBefore: "and then i", sources: sourcesKnowing(["i", "it", "in"], languageModel: model)
        )?.words

        // #then the word offered back is the pronoun as it is written, so a pick capitalizes it
        XCTAssertTrue(words?.contains("I") ?? false)
        XCTAssertFalse(words?.contains("i") ?? true)
    }

    func test_possessiveWithItsApostrophe_isNotOfferedTheWordWithoutIt() {
        // #given a plural possessive, finished, and a slip lookup that calls it one letter from `parents`
        let prediction = NextWordPredictor.predict(
            textBefore: "I want the parents'", sources: sources(completions: [], fuzzyCompletions: ["parents"])
        )

        // #then a Tab cannot take the apostrophe back out
        XCTAssertFalse(prediction?.words.contains("parents") ?? false)
    }

    func test_wordWithACapitalInside_keepsItsSpellingAtTheStartOfASentence() {
        // #given the likeliest word after a sentence start is one written with a capital inside
        var sources = sources()
        sources.usualCapitals = { $0 == "the" ? "macOS" : nil }

        // #then it is not turned into `MacOS`
        XCTAssertEqual(NextWordPredictor.predict(textBefore: "Done. ", sources: sources)?.words.first, "macOS")
    }

    func test_twoMisspelledWordsLeftStanding_doNotSilenceTheStrip() {
        // #given two slips no list has, among English words
        let known: Set<String> = ["it", "was", "and", "be", "the", "to"]

        // #then the writer is still writing English, and the strip is what they need
        XCTAssertFalse(NextWordPredictor.isOtherLanguage("it was wierd and shuld ", model: model, isKnownWord: known.contains))
        XCTAssertFalse(NextWordPredictor.isOtherLanguage("shuld be wierd to ", model: model, isKnownWord: known.contains))
    }

    func test_threeUnknownWordsInFive_readAsAnotherLanguage() {
        let known: Set<String> = ["the", "to"]

        XCTAssertTrue(NextWordPredictor.isOtherLanguage("the pero como esta to ", model: model, isKnownWord: known.contains))
    }

    func test_threeToolNamesInAnEnglishSentence_doNotSilenceTheStrip() {
        // #given a sentence about tools no list has, well under way
        let known = Set("we are going to move all of the old and new settings from into for".split(separator: " ").map(String.init))
        func isOther(_ text: String) -> Bool { NextWordPredictor.isOtherLanguage(text, model: model, isKnownWord: known.contains) }
        let english = "we are going to move all of the old settings from "

        // #then it is still English, until four words in five are unknown
        XCTAssertFalse(isOther(english + "zorbctl and quexform into blarfible "))
        XCTAssertTrue(isOther(english + "zorbctl quexform blarfible and mirnoth "))
        // #and with nothing before them, or as many unknown words before, nothing has changed
        XCTAssertTrue(isOther("zorbctl and quexform into blarfible "))
        XCTAssertTrue(isOther("pero como esta to the old mirnoth vandel zorbctl and quexform into blarfible "))
    }

    func test_wordsFromTheSupplement_doNotReadAsAnotherLanguage() {
        // #given two English words in a row that the n-gram table has no entry for
        let text = "zorbling quexel blarfing "
        XCTAssertTrue(NextWordPredictor.isOtherLanguage(text, model: model))

        // #when the supplement knows them
        let known: Set<String> = ["zorbling", "quexel", "blarfing"]

        // #then the text is still English and the strip keeps predicting
        XCTAssertFalse(NextWordPredictor.isOtherLanguage(text, model: model, isKnownWord: known.contains))
    }

    func test_allCapsTyping_readsAsWordsAndPredictsInCaps() {
        let prediction = NextWordPredictor.predict(textBefore: "I WANT TO ", sources: sources())

        XCTAssertEqual(prediction?.words.first, "BE")
    }

    // MARK: - Capitals: one acronym is not shouting

    func test_oneAcronym_doesNotPutTheStripInCapitals() {
        // #given an ordinary sentence that ends in an acronym
        let prediction = NextWordPredictor.predict(textBefore: "We want to use NASA ", sources: sources())

        // #then the next word is offered in lowercase
        XCTAssertEqual(prediction?.words.first, "the")
    }

    func test_twoAcronymsAfterALowercaseWord_doNotPutTheStripInCapitals() {
        // #given two all-caps words in a row inside a lowercase sentence
        let prediction = NextWordPredictor.predict(textBefore: "We want the REST API ", sources: sources())

        // #then the sentence is still not shouted
        XCTAssertEqual(prediction?.words.first, "the")
    }

    func test_textOfNothingButKnownAcronyms_doesNotPutTheStripInCapitals() {
        // #given a text that is two words always written in capitals
        var sources = sources()
        sources.usualCapitals = { ["json": "JSON", "api": "API"][$0] }

        // #when predicting after them
        let prediction = NextWordPredictor.predict(textBefore: "JSON API ", sources: sources)

        // #then they say nothing about caps lock
        XCTAssertEqual(prediction?.words.first, "the")
    }

    func test_headingInCapitalsOnTheLineAbove_doesNotPutTheNextLineInCapitals() {
        // #given a heading of two words in capitals, and a new line under it
        let prediction = NextWordPredictor.predict(textBefore: "REST ROUTES\n", sources: sources())

        // #then the line under it is ordinary text
        XCTAssertEqual(prediction?.words.first, "The")
    }

    func test_wordsInCapitalsOnTheSameLine_stillPutTheStripInCapitals_underAnotherLine() {
        let prediction = NextWordPredictor.predict(textBefore: "see below\nTHIS IS GREAT ", sources: sources())

        XCTAssertEqual(prediction?.words.first, "THE")
    }

    func test_wordsInCapitals_putTheStripInCapitals() {
        // #given a writer in caps lock, three words in
        let prediction = NextWordPredictor.predict(textBefore: "THIS IS GREAT ", sources: sources())

        // #then the strip follows
        XCTAssertEqual(prediction?.words.first, "THE")
    }

    func test_aOneLetterWordInACapsLockSentence_keepsTheStripInCapitals() {
        // #given capitals that end in `A`, which is a capital in any sentence
        let prediction = NextWordPredictor.predict(textBefore: "THIS IS A ", sources: sources())

        // #then the words before it still decide
        XCTAssertEqual(prediction?.words.first, "THE")
    }

    func test_capitalLetterTypedInACapsLockSentence_isCompletedInCapitals() {
        let prediction = NextWordPredictor.predict(textBefore: "THIS IS G", sources: sources())

        XCTAssertEqual(prediction?.words.first, "GOOD")
    }

    func test_capitalLetterTypedAfterOneAcronym_isCompletedAsACapitalizedWord() {
        // #given one capital typed after an acronym: the start of a name, not caps lock
        let prediction = NextWordPredictor.predict(textBefore: "We want NASA G", sources: sources())

        // #then only the first letter is a capital
        XCTAssertEqual(prediction?.words.first, "Good")
    }

    func test_threeCapitalsTyped_areCompletedInCapitals_whateverCameBefore() {
        // #given a word begun in capitals with nothing in capitals before it
        let prediction = NextWordPredictor.predict(
            textBefore: "I think BEC", sources: sources(completions: ["because", "became"])
        )

        // #then a pick keeps the writer's capitals
        XCTAssertEqual(prediction?.words, ["BECAUSE", "BECAME"])
    }

    func test_acronymTypedInFull_isOfferedInThePluralWithALowercaseS() {
        // #given an acronym typed in a sentence that is not in capitals
        let prediction = NextWordPredictor.predict(
            textBefore: "We ship the SDK", sources: sources(completions: ["sdks", "sdkman"])
        )

        // #then its plural keeps the small `s`; a longer word is still completed in capitals
        XCTAssertEqual(prediction?.words, ["SDKs", "SDKMAN"])
    }

    func test_sameAcronymInACapsLockSentence_isMadePluralInCapitals() {
        let prediction = NextWordPredictor.predict(
            textBefore: "WE SHIP THE SDK", sources: sources(completions: ["sdks"])
        )

        XCTAssertEqual(prediction?.words, ["SDKS"])
    }

    func test_twoCapitalsTyped_areAShiftHeldTooLong_notCapsLock() {
        let prediction = NextWordPredictor.predict(textBefore: "GR", sources: sources())

        XCTAssertEqual(prediction?.words, ["Great"])
    }

    // MARK: - Abbreviations do not end a sentence

    func test_dotOfAnAbbreviation_doesNotStartASentence() {
        // #given texts whose last dot belongs to `e.g.`, `i.e.` or `vs.`, one of them in a bracket
        for text in ["We want e.g. ", "We want (i.e. ", "We want it vs. "] {
            let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

            // #then the next word continues the sentence in lowercase
            XCTAssertEqual(prediction?.words.first, "the", text)
        }
    }

    func test_dotsThatTrailOff_doNotStartASentence() {
        // #given a sentence that trails off in three dots, and one that ends in a single dot
        let trailing = NextWordPredictor.predict(textBefore: "We want... ", sources: sources())
        let ended = NextWordPredictor.predict(textBefore: "We want it. ", sources: sources())

        // #then only the single dot starts a new sentence, as the capitalizer reads them
        XCTAssertEqual(trailing?.words.first?.first?.isLowercase, true)
        XCTAssertEqual(ended?.words.first?.first?.isUppercase, true)
    }

    func test_noWithADot_isTheWordNo_andEndsTheSentence() {
        // #given `No.`, which the abbreviation list has for `no. 5` but which before a word is an answer
        let prediction = NextWordPredictor.predict(textBefore: "We want it? No. ", sources: sources())

        // #then a new sentence starts
        XCTAssertEqual(Set(prediction?.words.prefix(2) ?? []), ["I", "The"])
    }

    func test_initialOrDottedAcronym_doesNotStartASentence() {
        // #given texts whose last dot ends an initial or a dotted acronym
        for text in ["We want it in the U.S. ", "We want J. "] {
            let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

            // #then the next word continues the sentence in lowercase, as the capitalizer reads it
            XCTAssertEqual(prediction?.words.first, "the", text)
        }
    }

    func test_numberWithAFullStop_isNoInitial_andEndsTheSentence() {
        // #given a sentence that ends on a one-digit number
        let prediction = NextWordPredictor.predict(textBefore: "We want step 5. ", sources: sources())

        // #then the next word starts a sentence
        XCTAssertEqual(Set(prediction?.words.prefix(2) ?? []), ["I", "The"])
    }

    func test_closingQuoteAndASpace_doNotStartASentence() {
        // #given a quoted sentence closed by a straight or a curly quote, and the narration going on
        for text in ["She asked \"Why?\" ", "She said “Stop.” "] {
            let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

            // #then the next word continues the sentence in lowercase
            XCTAssertEqual(prediction?.words.first, "the", text)
        }
    }

    // MARK: - Line breaks

    func test_everyKindOfLineBreak_startsASentence() {
        // #given a line ended by each line break a field can hold
        for lineBreak in ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}"] {
            let prediction = NextWordPredictor.predict(textBefore: "We want it" + lineBreak, sources: sources())

            // #then the strip offers sentence openers, with their capital
            let name = lineBreak.unicodeScalars.map { String($0.value, radix: 16) }.joined()
            XCTAssertEqual(Set(prediction?.words.prefix(2) ?? []), ["I", "The"], name)
        }
    }

    // MARK: - The sentence start, read from the end of a long text

    func test_sentenceEndAtAnyDistanceFromTheCaret_isFoundAfterALongRunOnLine() {
        // #given a long line with no full stop, then a sentence end, then sentences of every length
        // up to well past the part of the text that is searched first
        let runOn = String(repeating: "and then we talked about the plan ", count: 200)
        let words = ["we", "e.g.", "Sam", "12", "going", "want", "to"]
        for length in stride(from: 0, through: 70, by: 3) {
            let sentence = (0..<length).map { words[($0 * 5 + length) % words.count] }.joined(separator: " ") + " "

            // #when the strip is drawn at the end of it
            let afterRunOn = NextWordPredictor.predict(textBefore: runOn + "Done. " + sentence, sources: sources())

            // #then it reads the same sentence as when nothing came before the end
            XCTAssertEqual(afterRunOn, NextWordPredictor.predict(textBefore: "Done. " + sentence, sources: sources()), "length \(length)")
        }
    }

    func test_sentenceStartBehindAnEndWithTooFewWords_isStillFound() {
        // #given a sentence of two words and a long run of dashes, longer than the end searched first
        let text = "We left. I want " + String(repeating: "-", count: 300) + " "

        // #when the strip is drawn
        let prediction = NextWordPredictor.predict(textBefore: text, sources: sources())

        // #then the dashes hold no word, and the sentence before them is the context
        XCTAssertEqual(prediction, NextWordPredictor.predict(textBefore: "We left. I want ", sources: sources()))
    }

    // MARK: - The sentence start for saved text

    func test_sentenceStartForSavedText_passesAbbreviationsAndDotsInsideAToken() {
        // #given finished sentences as a learner or the training record reads them
        let abbreviated: Substring = "Bring snacks, e.g. fruit or nuts"
        let addressed: Substring = "Done. See report.txt for more"

        // #when their start is asked for, with a dot needing a space after it to end a sentence
        let first = NextWordPredictor.sentenceStart(of: abbreviated, dotNeedsASpace: true)
        let second = NextWordPredictor.sentenceStart(of: addressed, dotNeedsASpace: true)

        // #then `e.g.` and the dot of the file name end nothing
        XCTAssertEqual(abbreviated[first...], "Bring snacks, e.g. fruit or nuts")
        XCTAssertEqual(addressed[second...], " See report.txt for more")
    }

    // MARK: - A word begun after an opening single quote

    func test_wordBegunAfterASingleQuote_isCompletedLikeAfterADoubleQuote() {
        // #given the same word begun against each kind of opening quote
        let afterSingle = NextWordPredictor.predict(textBefore: "I want 't", sources: sources())
        let afterDouble = NextWordPredictor.predict(textBefore: "I want \"t", sources: sources())

        // #then both are completed, and the quote is not part of the letters a pick replaces
        XCTAssertEqual(afterSingle, afterDouble)
        XCTAssertEqual(afterSingle, NextWordPrediction(prefix: "t", words: ["to", "the"]))
    }

    func test_apostropheInsideAWord_stillBelongsToTheWord() {
        let prediction = NextWordPredictor.predict(textBefore: "We don't k", sources: sources())

        XCTAssertEqual(prediction?.words.first, "know")
    }

    func test_singleQuoteWithNoLetterYet_getsNoSuggestions_likeADoubleQuote() {
        XCTAssertNil(NextWordPredictor.predict(textBefore: "I want '", sources: sources()))
    }

    // MARK: - Pieces of words are not words

    func test_piecesOfNumbers_areNeverOffered_withOrWithoutTheLanguageModel() {
        // #given a table that counted `5th`, `1990s`, `1st`, `5h` and `49ers` as a number and then a "word"
        let table = NextWordModelFixture.make([
            "<num>": (100, [("years", 40), ("th", 30), ("s", 10), ("st", 8), ("h", 5), ("a", 4), ("ers", 3)])
        ])
        let text = "It took 5 "
        let model = LanguageModelFixture.scores(textBefore: text, ["th": 0.5, "years": 0.2, "s": 0.1])
        func predict(_ languageModel: LanguageModelScores?) -> [String]? {
            NextWordPredictor.predict(textBefore: text, sources: NextWordPredictor.Sources(
                model: table,
                completions: { _, _ in [] },
                personal: { _ in nil },
                languageModel: { _ in languageModel }
            ))?.words
        }

        // #then only the words are left
        XCTAssertEqual(predict(nil), ["years", "a"])
        XCTAssertEqual(predict(model), ["years", "a"])
    }

    // MARK: - Ordinals and joined words are English

    func test_numbersWithLettersOnThem_doNotReadAsAnotherLanguage() {
        // #given two ordinals among the last four words
        let text = "we go 1st to 2nd "

        // #then the strip keeps predicting
        XCTAssertFalse(NextWordPredictor.isOtherLanguage(text, model: model))
    }

    func test_hyphenatedEnglishWords_doNotReadAsAnotherLanguage() {
        // #given two hyphenated words whose parts are English words
        let known: Set<String> = ["well", "known", "long", "term"]

        // #then neither counts as foreign
        XCTAssertFalse(NextWordPredictor.isOtherLanguage("a well-known, long-term ", model: model, isKnownWord: known.contains))
    }

    func test_hyphenatedWordsWithNoEnglishPart_stillReadAsAnotherLanguage() {
        XCTAssertTrue(NextWordPredictor.isOtherLanguage("the zorb-quexel blar-fnop quib-zat ", model: model))
    }

    func test_aSlipInThePrefixStillOffersTheWord() {
        // #given "gonig" is typed where "going" was meant
        var sources = sources()
        sources.fuzzyCompletions = { prefix, _ in prefix == "gon" ? ["going", "gone"] : [] }

        // #when predicting after the slip
        let prediction = NextWordPredictor.predict(textBefore: "I am gon", sources: sources)

        // #then the forgiven completions are offered
        XCTAssertEqual(prediction?.words.contains("going"), true)
    }

    func test_shortPrefixes_areNotForgiven() {
        var sources = sources()
        sources.fuzzyCompletions = { _, _ in ["zebra"] }

        let prediction = NextWordPredictor.predict(textBefore: "I want to g", sources: sources)

        XCTAssertEqual(prediction?.words.contains("zebra"), false)
    }

    func test_contextTokens_matchTheBuilderRules() {
        XCTAssertEqual(
            NextWordPredictor.contextTokens(of: "I don’t know Sam at 5"),
            ["<s>", "i", "don't", "know", "<name>", "at", "<num>"]
        )
    }

    func test_bundledModel_loadsAndPredictsEverydayEnglish() throws {
        let bundled = try XCTUnwrap(NextWordModel.bundled())
        let prediction = NextWordPredictor.predict(
            textBefore: "I would like ",
            sources: NextWordPredictor.Sources(
                model: bundled,
                completions: { _, _ in [] },
                personal: { _ in nil }
            )
        )

        XCTAssertEqual(prediction?.words.first, "to")
    }

    // MARK: - The writer's habits in the order

    /// Sources for a writer who has typed `total` words: `own` counts of their words, `after`
    /// counts following the one word before, `spread` in how many texts each appeared.
    private func writer(
        total: Int, own: [String: Int] = [:], after: [String: Int] = [:], afterTotal: Int = 0,
        spread: [String: Int] = [:], general: [String: Int] = [:], habits: NextWordPredictor.Habits = .init()
    ) -> NextWordPredictor.Sources {
        var sources = NextWordPredictor.Sources(
            model: NextWordModelFixture.make(["": (10, [("the", 10)])]),
            completions: { _, _ in [] },
            personal: { context in context.count == 1 && afterTotal > 0 ? (afterTotal, after) : nil }
        )
        sources.personalWords = { prefix in (total, own.filter { $0.key.hasPrefix(prefix) }) }
        sources.personalTotal = { total }
        sources.personalSpread = { spread[$0] ?? own[$0] ?? 0 }
        sources.generalCount = { general[$0] ?? 0 }
        sources.mix.habits = habits
        return sources
    }

    /// `signal` is common in general English and `stanza` is rare; counts as in the bundled list.
    private let general = ["signal": 30_000_000, "stanza": 300_000, "still": 300_000_000]

    func test_habits_nothingLearned_leavesTheScoresAlone() {
        // #given a writer who has typed nothing yet
        let scores = ["still": -2.0, "stanza": -3.0]

        // #when the habits are added
        let result = NextWordPredictor.withWritersHabits(scores, prefix: "st", context: ["the"], sources: writer(total: 0, general: general))

        // #then the order is the model's
        XCTAssertEqual(result, scores)
    }

    func test_habits_aWordTheWriterUsesFarMoreThanEnglishDoes_gains() {
        // #given 2,000 words typed, a rare word among them eight times in eight texts
        let sources = writer(total: 2_000, own: ["stanza": 8], general: general)

        // #when it competes with a common word the model prefers by a little
        let result = NextWordPredictor.withWritersHabits(["still": -2.0, "stanza": -3.0], prefix: "st", context: [], sources: sources)

        // #then the writer's word comes first
        XCTAssertGreaterThan(result["stanza"] ?? -.infinity, result["still"] ?? .infinity)
    }

    func test_habits_aCommonWordTypedOften_gainsNothing() {
        // #given a word typed as often as general English would have it (300M of 542G is 1.1 per 2,000)
        let sources = writer(total: 2_000, own: ["still": 1], general: general)

        // #when the habits are added
        let result = NextWordPredictor.withWritersHabits(["still": -2.0], prefix: "st", context: [], sources: sources)

        // #then its score has hardly moved
        XCTAssertEqual(result["still"] ?? 0, -2.0, accuracy: 0.05)
    }

    func test_habits_doNotOverturnAModelThatIsSure() {
        // #given the same habit, and a model that finds the other word 400 times likelier
        let sources = writer(total: 2_000, own: ["stanza": 8], general: general)

        // #when the habits are added
        let result = NextWordPredictor.withWritersHabits(["still": -1.0, "stanza": -7.0], prefix: "st", context: [], sources: sources)

        // #then the model's word stays first
        XCTAssertGreaterThan(result["still"] ?? -.infinity, result["stanza"] ?? .infinity)
    }

    func test_habits_aBurstInOneText_countsAsAFewUses() {
        // #given the same word typed 60 times, once in 20 texts and once all in one text
        let scores = ["stanza": -3.0]
        let habit = writer(total: 2_000, own: ["stanza": 60], spread: ["stanza": 20], general: general)
        let burst = writer(total: 2_000, own: ["stanza": 60], spread: ["stanza": 1], general: general)

        // #when the habits are added
        let asHabit = NextWordPredictor.withWritersHabits(scores, prefix: "st", context: [], sources: habit)["stanza"] ?? 0
        let asBurst = NextWordPredictor.withWritersHabits(scores, prefix: "st", context: [], sources: burst)["stanza"] ?? 0

        // #then the burst gains clearly less
        XCTAssertLessThan(asBurst, asHabit - 1)
    }

    func test_habits_whatTheWriterWroteAfterTheSameWord_gains() {
        // #given a writer who wrote `signal` after `the` six times, in six texts, of 40 uses of `the`
        let sources = writer(total: 2_000, after: ["signal": 6], afterTotal: 40, spread: ["signal": 6], general: general)

        // #when no letter is typed yet after `the`
        let result = NextWordPredictor.withWritersHabits(["signal": -4.0, "same": -4.0], prefix: "", context: ["the"], sources: sources)

        // #then their phrase is ahead of a word the model finds as likely
        XCTAssertGreaterThan(result["signal"] ?? -.infinity, result["same"] ?? .infinity)
    }

    func test_habits_aSightingAfterAWordWrittenAllDay_countsForLess() {
        // #given one sighting after a context seen 20 times, and one after a context seen 2,000 times
        let scores = ["signal": -4.0]
        let rare = writer(total: 5_000, after: ["signal": 1], afterTotal: 20, spread: ["signal": 1], general: general)
        let common = writer(total: 5_000, after: ["signal": 1], afterTotal: 2_000, spread: ["signal": 1], general: general)

        // #when the habits are added
        let afterRare = NextWordPredictor.withWritersHabits(scores, prefix: "", context: ["x"], sources: rare)["signal"] ?? 0
        let afterCommon = NextWordPredictor.withWritersHabits(scores, prefix: "", context: ["x"], sources: common)["signal"] ?? 0

        // #then the first says more
        XCTAssertGreaterThan(afterRare, afterCommon + 0.1)
    }

    func test_habitsOff_leavesTheScoresAlone() {
        // #given a writer with habits, and the habits turned off
        let sources = writer(total: 2_000, own: ["stanza": 8], general: general, habits: .off)
        let scores = ["still": -2.0, "stanza": -3.0]

        // #then nothing moves
        XCTAssertEqual(NextWordPredictor.withWritersHabits(scores, prefix: "st", context: [], sources: sources), scores)
    }

    func test_generalWordTotal_isTheSumOfTheBundledFrequencyDictionary() throws {
        // #given the dictionary the app ships
        let url = try XCTUnwrap(Bundle(for: SymSpellCorrector.self).url(forResource: "frequency_dictionary_en_82_765", withExtension: "txt")
            ?? Bundle.main.url(forResource: "frequency_dictionary_en_82_765", withExtension: "txt"))
        let contents = try String(contentsOf: url, encoding: .utf8)

        // #when its counts are added up
        let total = contents.split(separator: "\n").reduce(0.0) { sum, line in
            sum + (line.split(separator: " ").last.flatMap { Double($0) } ?? 0)
        }

        // #then the constant the habits divide by is that sum
        XCTAssertEqual(total, NextWordPredictor.generalWordTotal, accuracy: NextWordPredictor.generalWordTotal * 0.001)
    }
}

/// Encodes a table in the `CNW1` layout `Tools/ngram/export_binary.py` writes, so tests exercise the
/// real memory-mapped reader.
enum NextWordModelFixture {
    static func make(_ table: [String: (total: Int, entries: [(String, Int)])]) -> NextWordModel {
        var vocabulary = ["<s>", "<name>", "<num>"]
        func id(_ word: String) -> UInt16 {
            if let index = vocabulary.firstIndex(of: word) { return UInt16(index) }
            vocabulary.append(word)
            return UInt16(vocabulary.count - 1)
        }
        let rows = table.map { context, value in
            let ids = context.split(separator: " ").map { id(String($0)) }
            return (hash: NextWordModel.contextHash(ids), total: value.total, entries: value.entries.map { (id($0.0), $0.1) })
        }.sorted { $0.hash < $1.hash }
        var data = Data("CNW1".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let entryCount = rows.reduce(0) { $0 + $1.entries.count }
        append(UInt32(vocabulary.count))
        append(UInt32(rows.count))
        append(UInt32(entryCount))
        for word in vocabulary {
            data.append(UInt8(word.utf8.count))
            data.append(contentsOf: Array(word.utf8))
        }
        rows.forEach { append($0.hash) }
        rows.forEach { append(UInt32($0.total)) }
        var start: UInt32 = 0
        for row in rows {
            append(start)
            start += UInt32(row.entries.count)
        }
        append(start)
        rows.forEach { $0.entries.forEach { append($0.0) } }
        rows.forEach { $0.entries.forEach { append(UInt16($0.1)) } }
        return NextWordModel(data: data)!
    }
}
