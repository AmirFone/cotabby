import XCTest
@testable import Cotabby

/// Pins which words My Words offers to add: only words long enough for the word strip to save
/// keys on, while Settings can still add any word of three letters or more.
@MainActor
final class MyWordsOfferScopeTests: XCTestCase {
    private let shortWords = ["the", "this", "from", "their"]

    private func makeDefaults() -> UserDefaults {
        let suiteName = "cotabby.test.mywords.scope.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    func test_shortestWordOffered_isSix() {
        // #then the boundary is six letters
        XCTAssertEqual(MyWords.shortestWordOffered, 6)
    }

    func test_shortWords_areNeverOffered_howeverManyTimesTheyAreCorrected() {
        // #given an empty list
        let words = MyWords(defaults: makeDefaults())

        // #when each short word is corrected ten times
        let offers = shortWords.flatMap { word in (0..<10).compactMap { _ in words.noteCorrection(to: word) } }

        // #then none is offered
        XCTAssertEqual(offers, [])
    }

    func test_sixLetterWord_isOffered_atTheThirdCorrection() {
        // #given an empty list
        let words = MyWords(defaults: makeDefaults())

        // #when a six-letter word is corrected three times
        let offers = (0..<3).map { _ in words.noteCorrection(to: "should") }

        // #then the third correction offers it
        XCTAssertEqual(offers, [nil, nil, "should"])
    }

    func test_shortWords_leaveNoCorrectionCountsBehind() {
        // #given short words corrected many times
        let defaults = makeDefaults()
        let words = MyWords(defaults: defaults)
        shortWords.forEach { word in (0..<10).forEach { _ in _ = words.noteCorrection(to: word) } }

        // #when the stored counts are read
        let stored = defaults.dictionary(forKey: MyWords.correctionsKey) as? [String: Int] ?? [:]

        // #then none of the short words has an entry
        XCTAssertTrue(shortWords.allSatisfy { stored[$0] == nil })
    }

    func test_freshList_onTheSameStore_offersNothingForShortWords() {
        // #given short words corrected ten times, then the app starts again
        let defaults = makeDefaults()
        let first = MyWords(defaults: defaults)
        shortWords.forEach { word in (0..<10).forEach { _ in _ = first.noteCorrection(to: word) } }
        let restarted = MyWords(defaults: defaults)

        // #when they are corrected ten more times
        let offers = shortWords.flatMap { word in (0..<10).compactMap { _ in restarted.noteCorrection(to: word) } }

        // #then nothing is offered
        XCTAssertEqual(offers, [])
    }

    func test_addingShortWordInSettings_stillWorks() {
        // #given an empty list
        let words = MyWords(defaults: makeDefaults())

        // #when a short word is added by hand
        words.add("the")

        // #then it is on the list
        XCTAssertEqual(words.words, ["the"])
        XCTAssertTrue(words.contains("the"))
    }

    func test_declinedLongWord_isNotOfferedAgain() {
        // #given a long word the writer turned down
        let words = MyWords(defaults: makeDefaults())
        words.decline("necessary")

        // #when it is corrected six more times
        let offers = (0..<6).compactMap { _ in words.noteCorrection(to: "necessary") }

        // #then it is never offered
        XCTAssertEqual(offers, [])
    }

    func test_mixedCaseCorrections_countAsOneLongWord() {
        // #given an empty list
        let words = MyWords(defaults: makeDefaults())

        // #when the same long word is corrected in three casings
        let offers = ["Definitely", "definitely", "DEFINITELY"].map { words.noteCorrection(to: $0) }

        // #then the third is the offering one
        XCTAssertEqual(offers, [nil, nil, "DEFINITELY"])
    }

    func test_offerPanel_notesOneOffer_whenALongWordIsCorrectedThreeTimes() {
        // #given the offer panel over an empty list, collecting its notes
        let offer = MyWordsOfferPanelController(myWords: MyWords(defaults: makeDefaults()), secondsShown: 60)
        addTeardownBlock { offer.hide() }
        var notes: [TrainingNote] = []
        offer.onNote = { notes.append($0) }

        // #when a long word is corrected three times
        (0..<3).forEach { _ in offer.noteCorrection(to: "necessary", caretRect: nil) }

        // #then exactly one note says it was offered
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.kind, "myWords")
        XCTAssertEqual(notes.first?.how, "offered")
        XCTAssertEqual(notes.first?.word, "necessary")
    }

    func test_offerPanel_notesNothing_whenAShortWordIsCorrected() {
        // #given the offer panel over an empty list, collecting its notes
        let offer = MyWordsOfferPanelController(myWords: MyWords(defaults: makeDefaults()), secondsShown: 60)
        addTeardownBlock { offer.hide() }
        var notes: [TrainingNote] = []
        offer.onNote = { notes.append($0) }

        // #when a short word is corrected ten times
        (0..<10).forEach { _ in offer.noteCorrection(to: "this", caretRect: nil) }

        // #then no note is made and no offer is up
        XCTAssertEqual(notes, [])
        XCTAssertFalse(offer.isVisible)
    }
}
