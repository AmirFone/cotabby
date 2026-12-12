import CoreGraphics
import Foundation

/// File overview:
/// Where a finished word goes on its way to the writer's two word lists: the silent recent words
/// (`RecentWords`) and the ask-once "Always suggest" list (`MyWords`, through its prompt
/// `MyWordsOfferPanelController`). Also what a strip word's right-click menu does.
///
/// Its own type so the app's composition root only connects callbacks to it, and the rules of
/// which word counts for what sit in one place: learning off, a word the writer said never to
/// suggest, a spelling once fixed as a slip, a name, a term, an address.
///
/// Created once by `CotabbyAppEnvironment` and kept alive by the closures that call it.
@MainActor
final class WordListLearner {
    private let recentWords: RecentWords
    private let myWords: MyWords
    private let offer: MyWordsOfferPanelController
    private let coordinator: SuggestionCoordinator
    private let memory: PersonalCorrectionMemory
    /// Where the caret is now, so the prompt comes up on the writer's screen.
    var caretRect: () -> CGRect? = { nil }

    /// `coordinator`: for its spelling dictionary and checker, which judge whether a word is a term.
    init(
        recentWords: RecentWords, myWords: MyWords, offer: MyWordsOfferPanelController,
        coordinator: SuggestionCoordinator, memory: PersonalCorrectionMemory
    ) {
        self.recentWords = recentWords
        self.myWords = myWords
        self.offer = offer
        self.coordinator = coordinator
        self.memory = memory
    }

    /// The writer finished `word`: typed or picked, or a username or an address.
    /// - Parameter before: the sentence so far, empty at its start.
    func finished(_ word: String, before: String) {
        guard PersonalPhraseModel.isLearningEnabledInDefaults, !myWords.isNeverSuggested(word) else { return }
        recentWords.note(word)
        guard isWorthAskingAbout(word, before: before) else { return }
        offer.noteUse(of: word, onDay: Self.today(), caretRect: caretRect())
    }

    func menuChoice(_ choice: WordStripMenuChoice, for word: String) {
        switch choice {
        case .neverSuggest: myWords.neverSuggest(word)
        case .alwaysSuggest: myWords.add(word)
        }
    }

    /// Whether a word is the kind "Always suggest" is for, so its uses are counted
    /// (`MyWords.noteUse`): a username or an address, a name in the middle of a sentence, or a
    /// word the dictionary lacks that the system checker accepts (a term). Never a spelling that
    /// was ever fixed as a slip: typed the same way five times, a misspelling is still one.
    private func isWorthAskingAbout(_ word: String, before: String) -> Bool {
        guard memory.acceptedReplacements(for: word.lowercased()).isEmpty else { return false }
        if !MyWords.isPlainWord(word) { return true }
        // At a sentence's start every word has a capital, so only a capital inside one marks a name.
        if word.first?.isUppercase == true, !before.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        let corrector = coordinator.symSpellCorrector
        return corrector.isLoaded() && !corrector.isDictionaryWord(word.lowercased())
            && !coordinator.spellChecker.isTypo(word, language: SpellingDictionaryLanguage.english.rawValue)
    }

    /// The calendar day, for counting on how many days a word was typed.
    private static func today() -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}
