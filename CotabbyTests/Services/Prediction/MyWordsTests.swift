import XCTest
@testable import Cotabby

/// Pins the writer's word list: when a word is offered after corrections, what an answer does,
/// what the model is told, and that the language model's context keeps the list in a long text.
@MainActor
final class MyWordsTests: XCTestCase {
    private func makeWords() -> MyWords {
        let suiteName = "cotabby.test.mywords.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return MyWords(defaults: defaults)
    }

    // MARK: - Always suggest after uses

    func test_countsStoredOneAtATime_andOffTheMainThread_areReadBackByTheNextLaunch() throws {
        // #given a list storing as the app does, a use and a correction short of an offer for each word
        let suiteName = "cotabby.test.mywords.counts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let words = MyWords(defaults: defaults, writesInBackground: true)
        for _ in 1..<MyWords.usesBeforeOffer { XCTAssertNil(words.noteUse(of: "Kubernetes", onDay: "2026-12-21")) }
        for _ in 1..<MyWords.correctionsBeforeOffer { XCTAssertNil(words.noteCorrection(to: "necessary")) }
        words.add("rhythm")

        // #when the next launch reads what was stored
        PersonalDataDisk.waitUntilWritten()
        let next = MyWords(defaults: defaults)

        // #then one more of each makes the offer
        XCTAssertEqual(next.words, ["rhythm"])
        XCTAssertEqual(next.noteUse(of: "Kubernetes", onDay: "2026-12-22"), "Kubernetes")
        XCTAssertEqual(next.noteCorrection(to: "necessary"), "necessary")
    }

    func test_noteUse_asksAtTheFifthUse_onTheSecondDay() {
        // #given a name typed four times on one day
        let words = makeWords()
        let firstDay = (0..<4).map { _ in words.noteUse(of: "Rivera", onDay: "2026-12-11") }

        // #when it is typed again the next day
        let nextDay = words.noteUse(of: "Rivera", onDay: "2026-12-12")

        // #then only that use asks
        XCTAssertEqual(firstDay, [nil, nil, nil, nil])
        XCTAssertEqual(nextDay, "Rivera")
    }

    func test_noteUse_manyUsesOnOneDay_neverAsks() {
        // #given a word typed ten times in one afternoon
        let words = makeWords()

        // #when every use is counted
        let asks = (0..<10).compactMap { _ in words.noteUse(of: "Kubernetes", onDay: "2026-12-11") }

        // #then one task's burst is not asked about
        XCTAssertEqual(asks, [])
    }

    func test_noteUse_declinedWord_isNeverAskedAgain() {
        // #given an address the writer said no to
        let words = makeWords()
        words.decline(sampleAddress)

        // #when it is typed often over two days
        let asks = (0..<6).compactMap { words.noteUse(of: sampleAddress, onDay: "2026-12-1\($0 % 2)") }

        // #then it is not asked about
        XCTAssertEqual(asks, [])
    }

    func test_listedAddress_isOfferedByPrefix_butNotNamedToTheModel() {
        // #given a listed address and a listed word
        let words = makeWords()
        words.add(sampleAddress)
        words.add("rhythm")

        // #then the strip finds the address from three letters, and the model is told only the word
        XCTAssertEqual(words.token(startingWith: "sam"), sampleAddress)
        XCTAssertNil(words.token(startingWith: "sa"))
        XCTAssertEqual(words.modelLine, "My words: rhythm.\n")
    }

    func test_isWordWorthListing_takesUsernames_notSecrets() {
        // #then a username and an address can be listed, a random string and a number cannot
        XCTAssertTrue(MyWords.isWordWorthListing("sam_rivera"))
        XCTAssertTrue(MyWords.isWordWorthListing(sampleAddress))
        XCTAssertFalse(MyWords.isWordWorthListing("aK9$pL2xQ7"))
        XCTAssertFalse(MyWords.isWordWorthListing("4111111111111111"))
    }

    func test_neverSuggest_removesTheWordEverywhere_andAddUndoesIt() {
        // #given a listed word that is also a recent word
        let words = makeWords()
        let recent = RecentWords(commonWords: [])
        words.recentWords = recent
        words.add("Rivera")
        recent.note("Rivera")

        // #when the writer chooses Don't Suggest
        words.neverSuggest("rivera")

        // #then it leaves both lists and is never offered or asked about
        XCTAssertFalse(words.contains("Rivera"))
        XCTAssertEqual(recent.words, [])
        XCTAssertTrue(words.isNeverSuggested("Rivera"))
        XCTAssertNil(words.noteUse(of: "Rivera", onDay: "2026-12-12"))

        // #when they add it back by hand
        words.add("Rivera")

        // #then it is offered again
        XCTAssertFalse(words.isNeverSuggested("Rivera"))
    }

    func test_neverSuggest_ofAShortWord_isUndoneByAlwaysSuggest() {
        // #given a two-letter word the writer chose Don't Suggest for
        let words = makeWords()
        words.neverSuggest("to")
        XCTAssertTrue(words.isNeverSuggested("to"))

        // #when they choose Always Suggest for it
        words.add("to")

        // #then the strip may offer it again
        XCTAssertFalse(words.isNeverSuggested("to"))
    }

    func test_allowAgain_lifts_aDontSuggest() {
        let words = makeWords()
        words.neverSuggest("to")
        words.allowAgain("To")
        XCTAssertFalse(words.isNeverSuggested("to"))
        XCTAssertTrue(words.neverSuggested.isEmpty)
    }

    func test_wordIsOffered_atTheThirdCorrection_andNotBefore() {
        // #given an empty list
        let words = makeWords()

        // #when the writer corrects the same word three times
        let offers = (0..<3).map { _ in words.noteCorrection(to: "necessary") }

        // #then only the third correction offers it
        XCTAssertEqual(offers, [nil, nil, "necessary"])
    }

    func test_declinedWord_isNotOfferedAgain() {
        // #given a word the writer turned down
        let words = makeWords()
        words.decline("rhythm")

        // #when they correct it many more times
        let offers = (0..<6).compactMap { _ in words.noteCorrection(to: "rhythm") }

        // #then it is never offered
        XCTAssertEqual(offers, [])
    }

    func test_offerLeftUnanswered_comesBackAfterAsManyCorrections() {
        // #given a word offered once, with no answer
        let words = makeWords()
        _ = (0..<3).map { _ in words.noteCorrection(to: "separate") }

        // #when it is corrected three more times
        let offers = (0..<3).map { _ in words.noteCorrection(to: "separate") }

        // #then it is offered again at the third
        XCTAssertEqual(offers, [nil, nil, "separate"])
    }

    func test_addedWords_areNamedToTheModel_inOneLine() {
        // #given two words added
        let words = makeWords()
        words.add("necessary")
        words.add("Kubernetes")

        // #when the model's line is asked for
        let line = words.modelLine

        // #then it names both, in the order added, and ends the line
        XCTAssertEqual(line, "My words: necessary, Kubernetes.\n")
    }

    func test_storedList_isNamedToTheModel_fromTheFirstKey() {
        // #given a list saved by an earlier run
        let suiteName = "cotabby.test.mywords.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        MyWords(defaults: defaults).add("rhythm")

        // #when the app starts again
        let restarted = MyWords(defaults: defaults)

        // #then the model is told about it straight away
        XCTAssertEqual(restarted.modelLine, "My words: rhythm.\n")
    }

    func test_onlyTheNewestWords_areNamedToTheModel() {
        // #given more words than the model is told about
        let words = makeWords()
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        let many: [String] = (0..<(MyWords.wordsNamedToModel + 5)).map { index in
            let first = String(letters[index / 26])
            let second = String(letters[index % 26])
            return "word" + first + second
        }
        many.forEach(words.add)

        // #when the line is read
        let named = words.modelLine.dropFirst("My words: ".count).dropLast(2).components(separatedBy: ", ")

        // #then it holds the newest ones, no more
        XCTAssertEqual(named.count, MyWords.wordsNamedToModel)
        XCTAssertEqual(named.last, words.words.last)
    }

    func test_threeCorrections_bringUpTheOffer_andAnAddedWordIsNotOfferedAgain() {
        // #given the offer panel over an empty list
        let words = makeWords()
        let offer = MyWordsOfferPanelController(myWords: words)
        addTeardownBlock { offer.hide() }

        // #when the writer corrects the same word three times
        offer.noteCorrection(to: "necessary", caretRect: nil)
        let afterTwo = { offer.noteCorrection(to: "necessary", caretRect: nil); return offer.isVisible }()
        offer.noteCorrection(to: "necessary", caretRect: nil)

        // #then the offer is up after the third, not before
        XCTAssertFalse(afterTwo)
        XCTAssertTrue(offer.isVisible)
    }

    func test_correctionsInAnyCase_countAsOneWord() {
        // #given an empty list
        let words = makeWords()

        // #when the same word is corrected in three casings
        let offers = ["Necessary", "necessary", "NECESSARY"].map { words.noteCorrection(to: $0) }

        // #then the third counts as the third, and offers the word as last written
        XCTAssertEqual(offers, [nil, nil, "NECESSARY"])
    }

    func test_shortWordsAndFragments_areNeverCountedOrOffered() {
        // #given an empty list
        let words = makeWords()

        // #when fragments are corrected again and again
        let offers = (0..<5).flatMap { _ in ["ok", "v2", "x-", "--"].compactMap { words.noteCorrection(to: $0) } }

        // #then none is offered
        XCTAssertEqual(offers, [])
    }

    func test_addingByHand_trimsSpaces_andTakesBackADecline() {
        // #given a word the writer turned down earlier
        let words = makeWords()
        words.decline("rhythm")

        // #when they add it in Settings with stray spaces
        words.add("  rhythm \n")

        // #then it is on the list as the word itself
        XCTAssertEqual(words.words, ["rhythm"])
    }

    func test_removing_ignoresCase_andAWordRemovedCanComeBack() {
        // #given a listed word
        let words = makeWords()
        words.add("Kubernetes")

        // #when it is removed in another case, then corrected three times
        words.remove("kubernetes")
        let offers = (0..<3).map { _ in words.noteCorrection(to: "Kubernetes") }

        // #then it is gone, and can be offered again
        XCTAssertEqual(words.words, [])
        XCTAssertEqual(offers.last, "Kubernetes")
        XCTAssertEqual(words.modelLine, "")
    }

    func test_wordsWithAccentsOrAnApostrophe_canBeListed() {
        let words = makeWords()
        words.add("café")
        words.add("o’clock")

        XCTAssertEqual(words.words, ["café", "o’clock"])
    }


    func test_offer_isRecordedWithTheTextBeforeTheWord() {
        // #given the offer panel, and a word corrected in the middle of a sentence
        let offer = MyWordsOfferPanelController(myWords: makeWords())
        addTeardownBlock { offer.hide() }
        var notes: [TrainingNote] = []
        offer.onNote = { notes.append($0) }

        // #when the third correction brings the offer up
        (0..<3).forEach { _ in offer.noteCorrection(to: "necessary", before: "It was", caretRect: nil) }

        // #then the note says where in the sentence the word stood
        XCTAssertEqual(notes.map(\.how), ["offered"])
        XCTAssertEqual(notes.first?.before, "It was")
    }

    func test_offerAlreadyUp_ignoresOtherCorrections_untilItIsGone() {
        // #given one offer on screen
        let words = makeWords()
        let offer = MyWordsOfferPanelController(myWords: words, secondsShown: 60)
        addTeardownBlock { offer.hide() }
        (0..<3).forEach { _ in offer.noteCorrection(to: "necessary", caretRect: nil) }
        XCTAssertTrue(offer.isVisible)

        // #when another word is corrected three times meanwhile
        (0..<3).forEach { _ in offer.noteCorrection(to: "rhythm", caretRect: nil) }

        // #then the first offer stands and the second was not counted toward one
        offer.hide()
        let afterwards = (0..<2).map { _ in words.noteCorrection(to: "rhythm") }
        XCTAssertEqual(afterwards, [nil, nil])
    }

    func test_offerLeftAlone_goesAwayByItself() {
        // #given an offer that stays up only briefly
        let words = makeWords()
        let offer = MyWordsOfferPanelController(myWords: words, secondsShown: 0.05)
        (0..<3).forEach { _ in offer.noteCorrection(to: "necessary", caretRect: nil) }
        XCTAssertTrue(offer.isVisible)

        // #when that time passes
        let gone = expectation(description: "offer hidden")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if !offer.isVisible { gone.fulfill() }
        }

        // #then it is gone, and the word is not on the list
        wait(for: [gone], timeout: 2)
        XCTAssertFalse(words.contains("necessary"))
    }

    func test_languageModelContext_withThePreface_andAnEmptyField_readsTheLineAlone() {
        let context = LanguageModelContext.make(textBefore: "", preface: MyWords.line(for: ["rhythm"]))

        XCTAssertEqual(context?.key.text, "My words: rhythm.\n")
        XCTAssertEqual(context?.prefix, "")
    }

    func test_languageModelContext_withThePreface_stillHasNothingRightAfterAComma() {
        XCTAssertNil(LanguageModelContext.make(textBefore: "We are done,", preface: MyWords.line(for: ["rhythm"])))
    }

    func test_listedWords_areReadBackFromTheTextTheModelReads() {
        // #given the text the model reads, starting with the line
        let text = MyWords.line(for: ["Kubernetes", "kubectl"]) + "We ran the deploy"

        // #then the names come back, lowercased; a text without the line names none
        XCTAssertEqual(MyWords.listedWords(inTextRead: text), ["kubernetes", "kubectl"])
        XCTAssertEqual(MyWords.listedWords(inTextRead: "My words are mine.\nWe ran"), [])
        XCTAssertEqual(MyWords.listedWords(inTextRead: "We ran"), [])
    }

    func test_listedTermTheDictionaryLacks_isOfferedFromTheLineAlone() {
        // #given a lowercase term named only on the list, never yet in the field
        let text = MyWords.line(for: ["kubectl"]) + "We ran "

        // #when the writer's own words are read from that text, with and without the list
        let listed = TextVocabulary.read(text, isKnown: { _ in false }, listed: MyWords.listedWords(inTextRead: text))
        let unlisted = TextVocabulary.read(text, isKnown: { _ in false })

        // #then the list makes it offerable at once
        XCTAssertTrue(listed.contains { $0.lowercased == "kubectl" })
        XCTAssertFalse(unlisted.contains { $0.lowercased == "kubectl" })
    }

    func test_languageModelContext_afterAnUnderscore_readsAWordBeingTyped() {
        XCTAssertEqual(LanguageModelContext.make(textBefore: "what is my_na")?.prefix, "na")
        XCTAssertNotNil(LanguageModelContext.make(textBefore: "what is my_"))
    }

    func test_spelling_stillLeavesSnakeCaseIdentifiersWhole() {
        // #given an identifier joined by underscores, as in code
        let token: Substring = "snake_case"

        // #then the spelling engine does not split it into words to check
        XCTAssertNil(CurrentWordExtractor.joinedWords(in: token))
        XCTAssertTrue(CurrentWordExtractor.endsInJoinedWords("my_na"))
    }

    func test_noWords_tellTheModelNothing() {
        XCTAssertEqual(makeWords().modelLine, "")
    }

    func test_listedWord_isNotOfferedOrAddedTwice() {
        // #given a word already on the list
        let words = makeWords()
        words.add("necessary")

        // #when it is corrected again and added again in another case
        let offers = (0..<3).compactMap { _ in words.noteCorrection(to: "necessary") }
        words.add("Necessary")

        // #then nothing changed
        XCTAssertEqual(offers, [])
        XCTAssertEqual(words.words, ["necessary"])
    }

    func test_fragmentsAndNumbers_areNeverListed() {
        XCTAssertFalse(MyWords.isWordWorthListing("ok"))
        XCTAssertFalse(MyWords.isWordWorthListing("v2.0"))
        XCTAssertFalse(MyWords.isWordWorthListing("-ish"))
        XCTAssertTrue(MyWords.isWordWorthListing("follow-up"))
        XCTAssertTrue(MyWords.isWordWorthListing("don't"))
    }

    func test_forgetCounts_keepsTheListButForgetsDeclines() {
        // #given a listed word and a declined one
        let words = makeWords()
        words.add("necessary")
        words.decline("rhythm")

        // #when what was learned is cleared
        words.forgetCounts()

        // #then the writer's list stands, and the declined word can be offered again
        XCTAssertEqual(words.words, ["necessary"])
        let offers = (0..<3).compactMap { _ in words.noteCorrection(to: "rhythm") }
        XCTAssertEqual(offers, ["rhythm"])
    }

    func test_languageModelContext_keepsThePreface_whenALongTextIsCut() {
        // #given a field far longer than the model reads, and the word list's line
        let field = String(repeating: "We went to the shop and bought bread. ", count: 120)
        let preface = MyWords.line(for: ["necessary"])

        // #when the model's context is made
        let context = LanguageModelContext.make(textBefore: field + "nec", preface: preface)

        // #then the line still starts what the model reads, and the field's start was cut
        XCTAssertTrue(context?.key.text.hasPrefix(preface) ?? false)
        XCTAssertLessThan(context?.key.text.utf8.count ?? .max, field.utf8.count)
        XCTAssertEqual(context?.prefix, "nec")
    }

    func test_correctionsThatCount_areTheWritersOwn() {
        // #given each kind of journal event for the slip `nessesary`
        let kinds: [CorrectionJournal.Kind] = [.selfCorrected, .picked, .autoFixReplaced, .autoFixKept, .sentenceFixKept]

        // #when asking which word each corrected into
        let words = kinds.map { $0.wordCorrectedTo(typed: "nessesary", final: "necessary") }

        // #then the writer's corrections count, a fix Cotabby made and they kept does not
        XCTAssertEqual(words, ["necessary", "necessary", "necessary", nil, nil])
        XCTAssertEqual(CorrectionJournal.Kind.autoFixUndone.wordCorrectedTo(typed: "Lantern", final: "Lantern"), "Lantern")
    }
}
