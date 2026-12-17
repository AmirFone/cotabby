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
    /// What the spelling engine says about a word. Closures, not the engine itself, so the rules
    /// here can be tested without building the whole suggestion pipeline.
    struct SpellingChecks {
        /// Whether the spelling dictionary holds a lowercased word; nil until it has been read,
        /// about half a second after launch (`SymSpellCorrector.isLoaded`).
        var isDictionaryWord: (String) -> Bool?
        /// The system checker's verdict (`CurrentWordSpellChecker.isTypo`). Runs on the main
        /// thread at every finished word, so it is asked at most once per word.
        var isTypo: (String) -> Bool
    }

    /// Where a finished word stands, worked out once and read by both lists.
    private enum Standing {
        /// Not a plain word: a username, an address.
        case token
        /// A capital inside a sentence.
        case name
        /// In the spelling dictionary, or on the writer's own list.
        case known
        /// Missing from the dictionary, accepted by the system checker: a term.
        case term
        /// Missing from the dictionary, and the system checker calls it a typo.
        case unknown
        /// The dictionary is not read yet, and the system checker accepts it.
        case unjudged

        /// The kinds "Always suggest" is for (`isWorthAskingAbout` before this enum).
        var isWorthAsking: Bool {
            switch self {
            case .token, .name, .term: true
            case .known, .unknown, .unjudged: false
            }
        }
    }

    /// The spelling decisions that say the word as typed is wrong. Not `held` (nothing was
    /// offered) and not `offeredWrongWord`: that word is a real one the sentence made doubtful.
    static let decisionsThatFlag: Set<String> = ["fixed", "offered", "offeredChoices"]
    /// Bounds the per-launch sets of a long-running app; past it they start over.
    static let mostWordsHeld = 5_000

    private let recentWords: RecentWords
    private let myWords: MyWords
    private let offer: MyWordsOfferPanelController
    private let memory: PersonalCorrectionMemory
    private let spelling: SpellingChecks
    /// Words the spelling engine fixed or offered a fix for since launch (`spellingDecided`).
    private var flagged: Set<String> = []
    /// Words missing from the dictionary that the system checker flags, finished once since
    /// launch. The second finish is noted: a slip is rarely typed the same way twice in one
    /// sitting, the writer's acronyms and terms are (the checker flags most of them).
    private var unknownOnce: Set<String> = []
    /// Where the caret is now, so the prompt comes up on the writer's screen.
    var caretRect: () -> CGRect? = { nil }

    init(
        recentWords: RecentWords, myWords: MyWords, offer: MyWordsOfferPanelController,
        memory: PersonalCorrectionMemory, spelling: SpellingChecks
    ) {
        self.recentWords = recentWords
        self.myWords = myWords
        self.offer = offer
        self.memory = memory
        self.spelling = spelling
    }

    /// The writer finished `word`: typed or picked, or a username or an address.
    ///
    /// The recent list takes it unless it looks like a slip. Before this check every finished
    /// word went in, and a misspelling typed once took the Tab slot for its first three letters
    /// from then on, ahead of the word meant; Tab typed it back. Three signs of a slip, all
    /// cheap: the writer corrected that spelling before (`PersonalCorrectionMemory`), the
    /// spelling engine flagged it since launch (`spellingDecided`), or the dictionary lacks it
    /// and the system checker calls it a typo, the first time it is typed this launch.
    /// - Parameter before: the sentence so far, empty at its start.
    func finished(_ word: String, before: String) {
        guard PersonalPhraseModel.isLearningEnabledInDefaults, !myWords.isNeverSuggested(word) else { return }
        let key = word.lowercased()
        // A word the writer said is meant as typed (an undone fix, "as typed" on the bar) is no
        // slip, whatever was decided or accepted about it before. The spelling engine already
        // stops flagging it (`PersonalCorrectionMemory.isKept`); without this the list kept it
        // out until relaunch after an undo, and for good after one wrong fix typed past. A
        // correction made later takes the mark back off (`recordAccepted`), so a real slip the
        // writer once kept by mistake is blocked again.
        let isKept = memory.isKept(key)
        // Typed the same way five times, a spelling once fixed as a slip is still one.
        guard isKept || memory.acceptedReplacements(for: key).isEmpty else { return }
        let standing = standing(of: word, before: before)
        // Capitals held for emphasis or by caps lock say nothing about how an ordinary word is
        // spelled; remembered as typed, `CONFIRM` came back in capitals in the middle of a lowercase sentence.
        let shouted = word.filter(\.isLetter).count >= 2 && word == word.uppercased() && spelling.isDictionaryWord(key) == true
        if isKept || !flagged.contains(key), isWorthRemembering(key, standing) { recentWords.note(shouted ? key : word) }
        // A capital after a comma makes `Thanks` a name before the dictionary is asked, but the card
        // is for what the dictionary lacks: a word it holds is offered without being listed.
        guard standing.isWorthAsking, standing != .name || spelling.isDictionaryWord(key) != true else { return }
        offer.noteUse(of: word, onDay: Self.today(), caretRect: caretRect())
    }

    /// The spelling engine decided about a word (`SuggestionCoordinator.onSpellingDecision`).
    /// One it fixed or offered a fix for leaves the recent list and stays out until relaunch, or
    /// until the writer keeps it as typed (`finished`): the record showed those slips learned and
    /// then offered back in the Tab slot.
    func spellingDecided(_ decision: SpellingDecisionRecord) {
        guard Self.decisionsThatFlag.contains(decision.action) else { return }
        let key = decision.typed.lowercased()
        if flagged.count >= Self.mostWordsHeld { flagged.removeAll() }
        flagged.insert(key)
        recentWords.forget(key)
    }

    /// The writer corrected `typo` into another word (`PersonalCorrectionMemory.onCorrected`):
    /// a bar pick, an automatic fix kept or replaced, a word retyped. It was a slip, so it leaves
    /// the recent list, and `finished` keeps it out from now on.
    func corrected(_ typo: String) {
        recentWords.forget(typo)
    }

    func menuChoice(_ choice: WordStripMenuChoice, for word: String) {
        switch choice {
        case .neverSuggest: myWords.neverSuggest(word)
        case .alwaysSuggest: myWords.add(word)
        }
    }

    private func standing(of word: String, before: String) -> Standing {
        if !MyWords.isPlainWord(word) { return .token }
        // At a sentence's start every word has a capital, so only a capital inside one marks a name.
        // Inside means after a word: a list mark, a number or an opening quote or bracket
        // (`- Definately`, `2) Definately`) leaves the word first on its line, and taken for a
        // name it skipped the slip check below and was learned on its first finish.
        if word.first?.isUppercase == true, before.contains(where: \.isLetter) { return .name }
        if myWords.contains(word) { return .known }
        let inDictionary = spelling.isDictionaryWord(word.lowercased())
        if inDictionary == true { return .known }
        let isTypo = spelling.isTypo(word)
        if isTypo { return .unknown }
        return inDictionary == nil ? .unjudged : .term
    }

    private func isWorthRemembering(_ key: String, _ standing: Standing) -> Bool {
        guard standing == .unknown else { return true }
        if unknownOnce.contains(key) { return true }
        if unknownOnce.count >= Self.mostWordsHeld { unknownOnce.removeAll() }
        unknownOnce.insert(key)
        return false
    }

    /// The calendar day, for counting on how many days a word was typed.
    private static func today() -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}
