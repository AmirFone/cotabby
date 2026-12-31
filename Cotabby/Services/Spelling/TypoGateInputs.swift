import Foundation

/// File overview:
/// Everything the typo gate needs to know about the word at the caret, gathered for one prediction
/// cycle: is it misspelled, what could it be, does the previous word make one fix likelier, and has
/// Jev already ruled on it. Lookups are memoized per cycle because the gate asks about the same word
/// several times.
///
/// It depends only on `SpellingEngineDependencies`, not on the suggestion coordinator, so the
/// `cotabby-spell` command-line harness runs exactly the code the app runs.
@MainActor
struct SpellingEngineDependencies {
    let spellChecker: CurrentWordSpellChecker
    let symSpellCorrector: SymSpellCorrector
    let languageResolver: SpellingLanguageResolver
    let enabledLanguages: () -> [SpellingDictionaryLanguage]
    let memory: PersonalCorrectionMemory?
    let bigrams: BigramContextModel?
    let refiner: WordIntentRefiner?
    /// The text read is not the field's whole text (`FocusedInputSnapshot.textBeginsMidField`).
    var textBeginsMidField = false
    /// Whether the app draws the text at the caret as code: a code block or an inline code span
    /// that a chat app made from the backticks as they were typed, so the text read has none
    /// (see `AXHelper.isDrawnAsCode`). Asked only when a word is about to be changed unasked, since
    /// it is a round trip to the app. Nil, in the command-line replay, is never code.
    var isCaretInDrawnCode: (() -> Bool)?
    /// How often the writer has written `second` right after `first` (their own sentences), so a fix
    /// that fits the writer's phrasing outranks one that only fits books.
    var personalPairCount: ((_ first: String, _ second: String) -> Int)?
    /// How many times the writer has typed a word in their own finished sentences (see
    /// `PersonalPhraseModel.uses(of:)`), so a word of theirs can lead the bar for their slip.
    var personalWordUses: ((_ word: String) -> Int)?
    /// The n-gram table's likelihood of a word after the text before it (see
    /// `NextWordPredictor.contextScore`); up to three words of context against the bigrams' one.
    var sentenceContextScore: ((_ textBefore: String, _ word: String) -> Double)?
    /// The same score with the text read once: given the text before the word, a scorer for any
    /// word there (see `NextWordPredictor.contextScorer`). The ranker scores about twenty
    /// candidates against one text, and through `sentenceContextScore` each of them read the
    /// whole sentence again: 20 ms for a slip at the end of a long message. Nil falls back to
    /// `sentenceContextScore`, with the same answers.
    var sentenceContextScorer: ((_ textBefore: String) -> (String) -> Double)?
    /// The writer's own words (names, jargon) close to a misspelling; see `PersonalVocabulary`.
    var personalWords: ((_ typo: String) -> [PersonalVocabulary.Match])?
    /// The trained auto-fix judge; nil falls back to the score-and-margin rule.
    var autoFixModel: TreeEnsembleModel?
    /// The judge trained with finger slips as well; nil leaves the first judge alone.
    var keyboardFixModel: TreeEnsembleModel?
    /// How likely the word strip's language model finds each of `words` right after `textBefore`, as
    /// natural logarithms, nil for a word it does not know. Answered from what the model has already
    /// worked out, never by running it, since the fix is typed at the key; nil when it has nothing
    /// for that text (`WordLanguageModelService.likelihoodsInHand`).
    var wordLikelihoods: ((_ textBefore: String, _ words: [String]) -> [Double?]?)?
    /// The trained wrong-word judge for the sentence pass; nil falls back to the listed confusables.
    var wrongWordModel: TreeEnsembleModel?
    /// Set where the writer spells the American way: fixes come in that spelling (`neighbur` →
    /// `neighbor`, not `neighbour`). Nil leaves the ranker's choice alone.
    var americanSpellings: AmericanSpellings?
    /// The bundled software terms in the spelling dictionary, lowercase (see `TechnicalVocabulary`).
    /// The system checker calls most of them misspelled (`kubectl`, `upsert`); they are not.
    var technicalTerms: Set<String> = []
    /// Whether the writer put this word on their own list (My Words), and whether these letters
    /// start a word on it. A listed word is spelled the way the writer wants it: without this
    /// the gate went on flagging and fixing a name that had just been added.
    var isListedWord: ((_ word: String) -> Bool)?
    var isStartOfListedWord: ((_ lowercasedLetters: String) -> Bool)?
    /// Whether these letters are one of the writer's macOS text replacements (`omw`), which macOS
    /// expands at the space and Cotabby must not fix first. See `SystemTextReplacements`.
    var isSystemShortcut: ((_ lowercasedWord: String) -> Bool)?
    /// How a word with a known way of writing it is written, by lowercase word: the technical list's
    /// usual capitals (`oauth` → OAuth, `api` → API; see `TechnicalVocabulary.capitals`), else the
    /// casing the writer uses for one of their own words (`PersonalVocabulary.preferredCasing`, which
    /// is lowercase for a command such as `pwd`). Nil for an ordinary word. The word strip is given
    /// the same lookup (`NextWordPredictor.Sources.usualCapitals`), so both write a term one way.
    ///
    /// The capitalization rules use it to leave a correctly cased term alone and to recase toward
    /// the known form. Nil leaves them with `technicalTerms` and the kept words only.
    var usualCasing: ((_ lowercasedWord: String) -> String?)?
}

@MainActor
final class TypoGateInputs {
    /// A local answer this clear never costs a Jev call.
    private static let confidentScore = 0.85
    private static let confidentMargin = 0.3
    /// Mid-word, system guesses are only worth their cost from this many letters on.
    private static let nativeGuessMinimumMidWordLength = 6
    /// Real-word pairings this suspicious are worth asking Jev about even though they are not
    /// suspicious enough to flag locally.
    private static let jevRealWordRatio = 3.0
    private static let maximumJevOptions = 6
    /// How many of the ranker's candidates the trained model may reorder for a finished word.
    static let rerankPoolSize = 8

    private let dependencies: SpellingEngineDependencies
    private let precedingText: String
    private let textAfter: String
    private let previousWord: String?
    private var languageByWord: [String: SpellingDictionaryLanguage?] = [:]
    private var sourcesByWord: [String: SpellingCandidateSources] = [:]
    /// The evidence behind the last local ranking of each finished word, for `autoFixConfidence`.
    private var rankedByFinishedWord: [String: [RankedSpellingCandidate]] = [:]
    private var confidenceByFinishedWord: [String: Double] = [:]
    private var fitByFinishedWord: [String: Double] = [:]
    /// The trained wrong-word check's answer for each word. The decision is asked for at the
    /// key and again, of these same inputs, once the field has shown the key; the check (up
    /// to eight alternatives, each scored against the sentence) ran both times for every
    /// correctly spelled word, and the text it reads does not change in between.
    private var trainedRealWordByWord: [String: [SpellingCandidate]] = [:]
    /// `sentenceContextScore()`, once it has been built for this cycle's text.
    private var sentenceScorer: ((String) -> Double)?
    /// Lowercased personal word -> the casing the writer uses (`lindqvist` → Lindqvist).
    private var personalCasing: [String: String] = [:]
    private static let personalWordBaseLogCount = 8.0
    private static let personalWordLogCountPerUse = 0.25
    /// The settings of the last decision that left an unfinished word unranked.
    private var heldSettings: TypoGate.Settings?
    /// True once any answer in this cycle came from a Jev verdict rather than local evidence.
    private(set) var usedJevVerdict = false

    init(dependencies: SpellingEngineDependencies, precedingText: String, textAfter: String) {
        self.dependencies = dependencies
        self.precedingText = precedingText
        self.textAfter = textAfter
        previousWord = CurrentWordExtractor.wordBeforeTrailingWord(in: precedingText)
    }

    private var memory: PersonalCorrectionMemory? { dependencies.memory }
    private var refiner: WordIntentRefiner? { dependencies.refiner }

    func decide(settings: TypoGate.Settings) -> TypoGateDecision {
        // The caret is inside a word (`brox|wn`, a letter being put right by hand): the letters
        // before it are not a word to judge, and a fix for them would be typed in front of the
        // letters after it (`brownwn`). A space typed there does finish a word, and is judged.
        // A new word typed straight in front of another is judged like any word being typed.
        if !settings.newWordInFrontOfText, wordGoesOnAfterTheCaret, TypoGate.isMidWord(precedingText) {
            return .proceed
        }
        // The caret is inside a longer token (`exmaple|.com/start`, `smiht|@example.com`,
        // `retyr|_count`): what the letters before it belong to is the whole token, and a link,
        // an address or an identifier is left alone, as it is with the caret at its end.
        var isJoined = CurrentWordExtractor.extractTrailingWord(from: precedingText)?.result.isJoined == true
        if TypoGate.isMidWord(precedingText), let joined = tokenAcrossTheCaret() {
            guard let whole = CurrentWordExtractor.extract(from: joined) else { return .proceed }
            isJoined = isJoined || whole.isJoined
        }
        // A word joined to another by a dot or a slash (`users.nmae`) may be a name or an identifier:
        // the writer is shown a fix and decides. Nothing is changed for them there, not even a
        // capital, since a dot inside such a token is not the end of a sentence. The same holds
        // for a word inside code the writer marked with backticks (`git comit`): the command may
        // be meant as typed, so it is offered and never changed unasked. And for the first word of
        // a quotation, which may be quoted for how it is spelled (`it is called "adress `).
        if isJoined || isInsideMarkedCode || CurrentWordExtractor.opensAQuotation(precedingText) {
            return offeringOnly(settings: settings)
        }
        let decision = deciding(settings: settings)
        // Code a chat app drew from typed backticks has no backticks left in the text, so only
        // the app can say the caret is in it. The question is a round trip to the app, so it is
        // asked only of a word about to be changed: in a code block, `retrun` was fixed and the
        // `if` starting a line got a capital.
        if case .applyCorrection = decision, dependencies.isCaretInDrawnCode?() == true {
            return offeringOnly(settings: settings)
        }
        return decision
    }

    /// The decision with nothing changed unasked: the fix is offered, never made.
    private func offeringOnly(settings: TypoGate.Settings) -> TypoGateDecision {
        guard settings.offerTypoCorrections else { return .proceed }
        var offersOnly = TypoGate.Settings(
            suppressCompletionsOnTypo: settings.suppressCompletionsOnTypo, offerTypoCorrections: true, automaticallyFixTypos: false
        )
        offersOnly.choiceListMaximumMargin = settings.choiceListMaximumMargin
        offersOnly.singleOfferMinimumScore = settings.singleOfferMinimumScore
        offersOnly.midWordMinimumLength = settings.midWordMinimumLength
        let decision = TypoGate.resolve(
            precedingText: precedingText,
            settings: offersOnly,
            isTypo: isTypo,
            isWordInProgress: isWordInProgress,
            candidates: { self.candidates($0, isMidWord: $1, settings: settings) }
        )
        // A held word's `.suppress` only says that it is not ranked yet.
        if case .suppress = decision, !(settings.holdsUnfinishedWords && TypoGate.isMidWord(precedingText)) { return .proceed }
        return decision
    }

    /// The decision `decide` put off for an unfinished word, with its fixes ranked.
    func decideHeldWord() -> TypoGateDecision {
        guard var settings = heldSettings else { return .proceed }
        settings.holdsUnfinishedWords = false
        return decide(settings: settings)
    }

    private func candidates(_ word: String, isMidWord: Bool, settings: TypoGate.Settings) -> [SpellingCandidate] {
        guard isMidWord, settings.holdsUnfinishedWords else { return candidates(word, isMidWord: isMidWord) }
        // Nothing is looked up at the key itself, which the writer's next one waits behind. The pause
        // after it is used instead (`SuggestionCoordinator.getReadyForTheSpace`).
        heldSettings = settings
        return []
    }

    private func deciding(settings: TypoGate.Settings) -> TypoGateDecision {
        if let slip = caseSlipDecision(settings: settings) { return slip }
        let decision = TypoGate.resolve(
            precedingText: precedingText,
            settings: leavingNamesToTheWriter(settings),
            isTypo: isTypo,
            isWordInProgress: isWordInProgress,
            candidates: { self.candidates($0, isMidWord: $1, settings: settings) },
            realWordCandidates: realWordCandidates,
            autoFixConfidence: autoFixConfidence
        )
        let named = writingNamesInCapitals(decision)
        return settings.automaticallyFixTypos ? capitalizingIfNeeded(named) : named
    }

    /// Gives a fix that is a name its capital: `tuseday` becomes Tuesday, as `tuesday` typed right
    /// always has. The candidates come from a word list in lowercase, so a slip in a name used to
    /// end as a second mistake, `on tuesday`, unasked or picked from the bar.
    ///
    /// The system checker says which words are names, by the same test the typed word gets
    /// (`SpellingCandidateRanker.properNounCasing`): it rejects the word in lowercase and its first
    /// guess is the same letters with a capital. A name that is also a word (`march`, `bill`) passes
    /// in lowercase and is left alone, and so is a word the writer keeps in lowercase.
    private func writingNamesInCapitals(_ decision: TypoGateDecision) -> TypoGateDecision {
        func all(_ candidates: [SpellingCandidate]) -> [SpellingCandidate] {
            candidates.map { SpellingCandidate(term: nameInCapitals($0.term) ?? $0.term, score: $0.score) }
        }
        switch decision {
        case let .applyCorrection(typo, fix): return .applyCorrection(word: typo, correctedWord: nameInCapitals(fix) ?? fix)
        case let .offerCorrection(typo, fix): return .offerCorrection(word: typo, correctedWord: nameInCapitals(fix) ?? fix)
        case let .offerRankedCorrection(typo, candidates): return .offerRankedCorrection(word: typo, candidates: all(candidates))
        case let .offerChoices(typo, candidates): return .offerChoices(word: typo, candidates: all(candidates))
        case .proceed, .suppress, .offerRealWordFix: return decision
        }
    }

    private func nameInCapitals(_ word: String) -> String? {
        guard word == word.lowercased(), word.count > 2, word.allSatisfy(\.isLetter), !isWrittenInLowercase(word), isTypo(word) else {
            return nil
        }
        let guesses = dependencies.spellChecker.nativeCorrections(for: word, language: language(for: word)?.rawValue)
        return SpellingCandidateRanker.properNounCasing(of: word, native: guesses)
    }

    /// Whether the text after the caret carries on the word before it: a letter or a digit, or an
    /// apostrophe with a letter after it (`wasn|'t`, `couldn|’t`). Without the apostrophe case the
    /// stem of a contraction the writer went back into was judged as a finished slip, and taking
    /// the fix typed `was` in front of `'t`.
    private var wordGoesOnAfterTheCaret: Bool {
        guard let next = textAfter.first else { return false }
        if next.isLetter || next.isNumber { return true }
        return (next == "'" || next == "’") && textAfter.dropFirst().first?.isLetter == true
    }

    /// The whole token the caret sits inside when what follows the caret is a mark with more of
    /// the token after it (`.com/start`, `@example.com`, `_count`): the run of non-space text
    /// before the caret and the one after it, put together. Nil when the caret is not inside such
    /// a token. Marks with no letter or digit after them before a space (`recieve|. Thanks`,
    /// `recieve|...`, `teh|).`) only end the word, and the word is judged as before.
    private func tokenAcrossTheCaret() -> String? {
        guard let next = textAfter.first, !next.isWhitespace, !next.isLetter, !next.isNumber else { return nil }
        let rest = textAfter.prefix { !$0.isWhitespace }
        guard rest.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let start = precedingText.lastIndex(where: \.isWhitespace).map { precedingText.index(after: $0) } ?? precedingText.startIndex
        return String(precedingText[start...]) + rest
    }

    /// The settings without the automatic fix, for a capitalized word inside a sentence that is
    /// also a key of the certain-misspellings table.
    ///
    /// That table says "nobody means these letters", which holds for the lowercase word and not
    /// for a name: a brand or a surname spelled like a common slip was replaced at the space
    /// with no offer, because a fix from the table skips the model and is always certain. With a
    /// capital in the middle of a sentence the writer is shown the fix and decides. A word that
    /// starts its line keeps the automatic fix: a new line in a chat message or a list starts
    /// with a capital and often follows a line with no full stop.
    private func leavingNamesToTheWriter(_ settings: TypoGate.Settings) -> TypoGate.Settings {
        guard settings.automaticallyFixTypos,
              let word = CurrentWordExtractor.extractTrailingWord(from: precedingText)?.result.word,
              KnownMisspellings.fix(for: word) != nil, isCapitalizedMidSentence(word) else { return settings }
        let before = CurrentWordExtractor.textBeforeTrailingWord(in: precedingText) ?? ""
        // Also behind a list mark (`- Dont`, `> Dont`): still the first word of its line.
        let lineSoFar = before.reversed().prefix { !$0.isNewline }
        let startsItsLine = lineSoFar.count < before.count && lineSoFar.allSatisfy { $0.isWhitespace || "-*•>".contains($0) }
        guard !startsItsLine else { return settings }
        var offered = settings
        offered.automaticallyFixTypos = false
        return offered
    }

    /// A finished word with a Shift-key slip (`THe`, `kKing`): fixed by shape before the spell
    /// checker is asked, since it either accepts these or guesses at other words (see `CaseSlip`).
    /// A word that only has the shape of a slip is left to the ordinary gate below.
    private func caseSlipDecision(settings: TypoGate.Settings) -> TypoGateDecision? {
        guard settings.suppressCompletionsOnTypo, settings.automaticallyFixTypos || settings.offerTypoCorrections,
              let current = CurrentWordExtractor.extractTrailingWord(from: precedingText),
              current.trailingSpaceCount == 1 || !current.trailingPunctuation.isEmpty else { return nil }
        let word = current.result.word
        guard memory?.isKept(word) != true,
              let fix = CaseSlip.fix(
                  for: word,
                  isWord: { self.dependencies.symSpellCorrector.isDictionaryWord($0) },
                  acceptedSpelling: acceptedSpelling(ofRecased:)
              ) else {
            return nil
        }
        if settings.automaticallyFixTypos, current.trailingSpaceCount == 1 {
            return .applyCorrection(word: word, correctedWord: fix)
        }
        return settings.offerTypoCorrections ? .offerCorrection(word: word, correctedWord: fix) : nil
    }

    /// How the word `CaseSlip` made by undoing a Shift slip is written, or nil when it is not a word
    /// that way. Two capitals and then lowercase is also how some words are written (`OAuth`, `GHz`,
    /// `OSes`), so the recased word has to earn its place:
    /// - a word with a known way of writing it takes that form (`JSon` → JSON), and when that is
    ///   what was typed, `CaseSlip` has nothing to fix (`OAuth`);
    /// - a software term with no known capitals stays as typed. The dictionary holds terms in
    ///   lowercase and `isTypo` accepts them in any casing, so nothing here could tell `Oauth` from
    ///   a real word;
    /// - otherwise it must pass the same spelling check as a typed word (`The` does; `Ghz` and
    ///   `Oses` do not). When it fails, the system checker may still know these letters as a name
    ///   with capitals of its own (`Iphone` → iPhone), the same lookup that turns `iphone` into
    ///   iPhone. That costs a round of system guesses, which is fine here: it is only reached for a
    ///   slip-shaped word whose plain recasing was rejected.
    private func acceptedSpelling(ofRecased recased: String) -> String? {
        let lowered = recased.lowercased()
        if let usual = dependencies.usualCasing?(lowered) { return usual }
        if dependencies.technicalTerms.contains(lowered) { return nil }
        if !isTypo(recased) { return recased }
        let guesses = dependencies.spellChecker.nativeCorrections(for: lowered, language: language(for: lowered)?.rawValue)
        return SpellingCandidateRanker.properNounCasing(of: lowered, native: guesses)
    }

    /// Folds sentence-start and `I` capitalization into the decision for a just-finished word, so a
    /// typo at the start of a sentence becomes `The` in one edit rather than `the` and then `The`.
    private func capitalizingIfNeeded(_ decision: TypoGateDecision) -> TypoGateDecision {
        guard let current = CurrentWordExtractor.extractTrailingWord(from: precedingText),
              current.trailingSpaceCount == 1 else {
            return decision
        }
        let word = current.result.word
        let before = CurrentWordExtractor.textBeforeTrailingWord(in: precedingText) ?? ""
        // The same rule for the word as typed and for a fix: a slip of a lowercase term at the start
        // of a sentence becomes the term (`josn` → json), not a capitalized form of it.
        let capitalized = { (text: String) in
            SentenceCapitalization.capitalized(text, textBefore: before, isLeftAsTyped: self.isWrittenInLowercase)
        }
        switch decision {
        case let .applyCorrection(typo, fix):
            return .applyCorrection(word: typo, correctedWord: capitalized(fix) ?? fix)
        case .proceed:
            guard !SentenceCapitalization.isListMarker(word, closedBy: current.trailingPunctuation, textBefore: before),
                  let capitalized = capitalized(word) else { return decision }
            return .applyCorrection(word: word, correctedWord: capitalized)
        default:
            return decision
        }
    }

    /// Whether a lowercase word is right as it stands even at the start of a sentence: a software
    /// term (`kubectl`, `json`), a word the writer chose to keep, or a word with a known way of
    /// writing it (`api` is API, the writer's own `pwd` is pwd). The writer typed such a word in
    /// lowercase on purpose, and a first-letter capital would give it a form nobody uses (`Json`,
    /// `Javascript`). The exception is a word whose known form is exactly that capital (the
    /// writer's own `lindqvist` → Lindqvist): there the capital is the known form.
    private func isWrittenInLowercase(_ word: String) -> Bool {
        let lowered = word.lowercased()
        if dependencies.technicalTerms.contains(lowered) || memory?.isKept(word) == true { return true }
        if SentenceCapitalization.commandNames.contains(lowered) { return true }
        guard let usual = dependencies.usualCasing?(lowered) else { return false }
        return usual != word.prefix(1).uppercased() + word.dropFirst()
    }

    /// See `SuggestionCoordinator.wordsLeftStanding`, which this is the body of. It lives here so
    /// the command-line replay judges a finished line by the same rule as the app.
    static func wordsLeftStanding(in sentence: String, dependencies: SpellingEngineDependencies, settings: TypoGate.Settings) -> [String] {
        var seen: Set<String> = []
        return WordToken.tokens(in: sentence).compactMap { token -> String? in
            let word = token.text
            guard !token.isJoined, word.count >= 3, word.allSatisfy(\.isLetter), seen.insert(word.lowercased()).inserted,
                  KnownMisspellings.fix(for: word) == nil else { return nil }
            let inputs = TypoGateInputs(
                dependencies: dependencies, precedingText: String(sentence[..<token.range.upperBound]) + " ", textAfter: ""
            )
            guard inputs.isTypo(word) else { return nil }
            _ = inputs.decide(settings: settings)
            return (inputs.autoFixConfidence(word) ?? 0) < mostConfidenceInAFixOfAnOwnWord ? word : nil
        }
    }

    /// Above this the engine's first fix is right more often than not, and the word is a slip.
    static let mostConfidenceInAFixOfAnOwnWord = 0.5

    func isTypo(_ word: String) -> Bool {
        guard memory?.isKept(word) != true, dependencies.isListedWord?(word) != true,
              !dependencies.technicalTerms.contains(word.lowercased()),
              dependencies.isSystemShortcut?(word.lowercased()) != true else { return false }
        // `cant` and `thats` pass the system checker but are almost always a dropped apostrophe;
        // every `KnownMisspellings` key is a non-word or near-certain slip.
        if KnownMisspellings.fix(for: word) != nil { return true }
        return dependencies.spellChecker.isTypo(word, language: language(for: word)?.rawValue)
    }

    /// Could these letters still become a word that is spelled right? Yes when a common
    /// dictionary word starts with them, and also when a bundled software term or a word the
    /// writer keeps does. Those two were not asked: "common" means the 30,000 most frequent
    /// words, most software terms are below that, so `debounc` and `cloudfo` were flagged as
    /// misspellings one letter before they became `debounce` and `cloudformation` (305 of the
    /// 1,067 bundled terms had such a start), and a kept name was flagged on its way to being
    /// typed in full.
    ///
    /// The `n't` contractions are a third such case. They sit at the end of the dictionary with a
    /// count below the common-word floor, so no common word starts with `didn` or `weren`, and
    /// one key before the apostrophe the stem got a bar offering `did` (taking it and typing on
    /// gave `did't`). So letters that are the stem of a contraction in the dictionary are a word
    /// in progress too.
    func isWordInProgress(_ word: String) -> Bool {
        // Asked on its own: `sources` also looks up every word a slip, a sound or a missing letter
        // away, a walk over thousands of dictionary words, and this runs for each letter of each
        // word as it is typed, where the answer is nearly always yes and the rest is thrown away.
        let lowered = word.lowercased()
        if let language = language(for: word), dependencies.symSpellCorrector.isCommonWordPrefix(lowered, language: language)
            || dependencies.symSpellCorrector.isDictionaryWord(lowered + "'t", language: language) {
            return true
        }
        return dependencies.technicalTerms.contains { $0.hasPrefix(lowered) } || memory?.isStartOfKeptWord(lowered) == true
            || dependencies.isStartOfListedWord?(lowered) == true
    }

    func candidates(_ word: String, isMidWord: Bool) -> [SpellingCandidate] {
        let personal = acceptedFixes(for: word)
        if let verdict = refiner?.verdict(for: jevKey(for: word)) {
            let mapped = WordIntentVerdictMapper.candidates(from: verdict, typedWord: word, personal: personal)
            if !mapped.candidates.isEmpty {
                usedJevVerdict = true
                return mapped.candidates
            }
        }
        let rank = { (native: [String]) -> [SpellingCandidate] in
            let ranked = { (history: [String: Int]) in
                SpellingCandidateRanker.rankDetailed(
                    word: word,
                    isMidWord: isMidWord,
                    sources: self.sources(for: word, isMidWord: isMidWord),
                    native: native,
                    personal: history,
                    contextCount: self.contextCount(for: word),
                    personalContextCount: self.personalContextCount(),
                    sentenceContextScore: self.sentenceContextScore(),
                    limit: isMidWord ? SpellingCandidateRanker.maxCandidates : Self.rerankPoolSize
                )
            }
            guard !isMidWord else {
                return self.inPreferredSpelling(ranked(personal).map(self.inPersonalCasing)).map(\.candidate)
            }
            let judged = self.withTheWritersOwnWordFirst(
                self.judgedWithoutLeadingHabit(word: word, personal: personal, ranked: ranked)
                    ?? self.orderedByModel(ranked(personal), word: word),
                word: word
            )
            let ordered = self.inPreferredSpelling(judged.map(self.inPersonalCasing))
            self.rankedByFinishedWord[word] = ordered
            return ordered.prefix(SpellingCandidateRanker.maxCandidates).map(\.candidate)
        }
        // NSSpellChecker guesses cost 8–12 ms, most of a slow keystroke, and on a short fragment they
        // guess at a finished word that is not there yet. Mid-word the dictionary's prefix index
        // answers "which word is this becoming" in about a millisecond, so the system is asked only
        // once enough letters exist to name jargon the dictionary lacks (Kubernetes).
        if isMidWord, word.count < Self.nativeGuessMinimumMidWordLength {
            return rank([])
        }
        return rank(dependencies.spellChecker.nativeCorrections(for: word, language: language(for: word)?.rawValue))
    }

    /// How often the writer made each fix for this slip, as far as it may count here.
    ///
    /// A capitalized word inside a sentence is a name. The history is stored under the lowercase
    /// slip, so the habit of fixing `wil` to `will` would otherwise rewrite the name `Wil`. For such
    /// a word every count stops one short of `habitAutoCount`: the habitual fix may still lead the
    /// bar, and it is never typed for the writer on the strength of the habit.
    ///
    /// A slip whose last outcomes agree (`PersonalCorrectionMemory.settledFix`) counts as that
    /// one fix, made often enough to be made for the writer, whatever the older counts say:
    /// what they mean by the slip now outvotes what was once typed for them.
    private func acceptedFixes(for word: String) -> [String: Int] {
        var accepted = memory?.acceptedReplacements(for: word) ?? [:]
        if let settled = memory?.settledFix(for: word) {
            accepted = [settled: max(accepted[settled] ?? 0, SpellingCandidateRanker.habitAutoCount)]
        }
        guard isCapitalizedMidSentence(word) else { return accepted }
        return accepted.mapValues { min($0, SpellingCandidateRanker.habitAutoCount - 1) }
    }

    /// Where the writer's own history stands for this slip, for the training record: `settled`
    /// (their last fixes agree, so it is made for them), `lifetime` (made for them on the count
    /// of all their fixes), `leads` (shown first, not made) or `split` (they fix it more than
    /// one way and none leads), with how often they made their first and second fix. Nil for a
    /// slip they have never fixed.
    func habit(for word: String) -> Habit? {
        let all = memory?.acceptedReplacements(for: word) ?? [:]
        let counts = all.values.sorted(by: >)
        guard let most = counts.first else { return nil }
        let rival = counts.dropFirst().first ?? 0
        if memory?.settledFix(for: word) != nil { return Habit(how: "settled", uses: most, rival: rival) }
        guard let habit = SpellingCandidateRanker.habitualFix(in: all) else { return Habit(how: "split", uses: most, rival: rival) }
        let isMadeForThem = habit.count >= SpellingCandidateRanker.habitAutoCount
            && habit.count >= SpellingCandidateRanker.habitAutoDominance * habit.rival
        return Habit(how: isMadeForThem ? "lifetime" : "leads", uses: most, rival: rival)
    }

    /// What `habit(for:)` answers.
    struct Habit: Equatable {
        let how: String
        let uses: Int
        let rival: Int
    }

    /// The ranking for a slip whose habitual fix leads the bar but is not yet made for the writer
    /// (made `habitLeadCount` times, fewer than `habitAutoCount`), when that fix would have come
    /// first with no history at all. Nil otherwise, which leaves the habit-led ranking in charge.
    ///
    /// A fix made twice is promised a place at the head of the bar and nothing more. The ranker gives
    /// it that place with a lead too small to be applied (`habitLead`), and `orderedByModel` leaves
    /// that order alone. But most twice-made fixes are ones Cotabby made itself, twice, because it
    /// was already sure (`teh` → the); the bar must not come back for those on the third time. So
    /// the slip is ranked once more as if nothing had been learned: when the same fix comes first
    /// there too, that ranking and its confidence decide, exactly as they did the first two times.
    private func judgedWithoutLeadingHabit(
        word: String, personal: [String: Int], ranked: ([String: Int]) -> [RankedSpellingCandidate]
    ) -> [RankedSpellingCandidate]? {
        guard let habit = SpellingCandidateRanker.habitualFix(in: personal),
              habit.count < SpellingCandidateRanker.habitAutoCount else { return nil }
        let unassisted = orderedByModel(ranked([:]), word: word)
        return unassisted.first?.candidate.term.lowercased() == habit.term ? unassisted : nil
    }

    /// The judged candidates with the writer's own word moved first, when there is one
    /// (`SpellingCandidateRanker.writersOwnWordFirst`). The judge's confidence was for another
    /// word, so none is left: the bar is shown and the writer picks.
    private func withTheWritersOwnWordFirst(_ judged: [RankedSpellingCandidate], word: String) -> [RankedSpellingCandidate] {
        guard let uses = dependencies.personalWordUses,
              let reordered = SpellingCandidateRanker.writersOwnWordFirst(judged, typo: word, uses: uses) else { return judged }
        confidenceByFinishedWord[word] = 0
        return reordered
    }

    /// The model's probability that the best fix for a just-ranked finished word is the intended
    /// word; nil when the score rule should decide instead (see `orderedByModel`).
    func autoFixConfidence(_ word: String) -> Double? {
        confidenceByFinishedWord[word]
    }

    /// Puts a finished word's candidates in the trained model's order and remembers its probability
    /// for the first one. The model is asked about each candidate in turn; eight candidates cost a
    /// few thousand comparisons, well under a tenth of a millisecond.
    ///
    /// Three cases keep the ranker's own order and the score rule, because the model's training rows
    /// had none of them: a fix from the certain-misspellings table, a word that is a name the system
    /// knows (`hungary` stays a choice between Hungary and hungry), and a fix this writer has
    /// already made twice, where their habit leads and the model has no say (unless the fix would
    /// lead without the habit as well; see `judgedWithoutLeadingHabit`).
    private func orderedByModel(_ ranked: [RankedSpellingCandidate], word: String) -> [RankedSpellingCandidate] {
        confidenceByFinishedWord[word] = nil
        guard let model = dependencies.autoFixModel, let top = ranked.first, !top.signals.isKnownFix,
              !ranked.contains(where: { $0.signals.isProperNoun || $0.signals.personalAccepted >= SpellingCandidateRanker.habitLeadCount }),
              !SpellingCandidateRanker.holdsTwoOfTheWritersFixes(ranked)
        else { return ranked }
        let capitalized = isCapitalizedMidSentence(word)
        let features = ranked.indices.map {
            AutoFixFeatures.vector(typo: word, ranked: ranked, index: $0, capitalizedMidSentence: capitalized)
        }
        let scored = ranked.indices.map { (candidate: ranked[$0], probability: model.probability(features: features[$0])) }
        // Stable: equal probabilities keep the ranker's order.
        let ordered = scored.enumerated().sorted { lhs, rhs in
            lhs.element.probability != rhs.element.probability
                ? lhs.element.probability > rhs.element.probability
                : lhs.offset < rhs.offset
        }
        let candidates = ordered.map(\.element.candidate)
        confidenceByFinishedWord[word] = ordered.first.map { first in
            [
                first.element.probability,
                secondOpinion(on: first.offset, ranked: ranked, features: features, from: model) ?? 0,
                opinionOfTheSentence(on: word, candidates: candidates, judged: first.element.probability, threshold: model.threshold) ?? 0
            ].max() ?? 0
        }
        // Asked and not made: whatever the judge says, it is under the threshold.
        if Self.mayBeTwoWordsRunTogether(candidates) { confidenceByFinishedWord[word] = 0 }
        return candidates
    }

    /// Whether the slip may be two words with the space between them missed, while the first
    /// candidate is one other word: `contactus` read as `contacts`, `canagain` as `canadian`.
    ///
    /// The judge was trained on misspellings of single words, so to it the two words are only a
    /// weak rival, and it was sure enough to type the wrong one. A missed space is an ordinary slip
    /// for a fast writer, and a changed word is harder to notice afterwards than two words without
    /// their space. So the bar shows both and the writer picks.
    ///
    /// Only for two words the pair table knows to follow each other (it counts 0 for the rest),
    /// which hardly any misspelling of one word divides into by chance.
    private static func mayBeTwoWordsRunTogether(_ ranked: [RankedSpellingCandidate]) -> Bool {
        guard let first = ranked.first, first.signals.splitPairLog == nil else { return false }
        return ranked.dropFirst().contains { ($0.signals.splitPairLog ?? 0) > 0 }
    }

    /// What the keyboard judge adds for the candidate the first judge put first: its own
    /// confidence, read against the first judge's threshold, when it puts that same candidate
    /// first too. Nil when there is no second judge or the two disagree about the word.
    ///
    /// Why two judges and not one better one: the first was trained on recorded misspellings,
    /// which are mostly spelling beliefs (`sayed`, `wher`), and is cautious about finger slips: of
    /// the slips whose first candidate was right on a recorded day it fixed four swaps in five
    /// but one neighbouring-key slip in five. A judge trained with generated finger slips fixes
    /// far more of those, and on its own orders the candidates of a few short, ambiguous forms
    /// worse (`sayed` as `stayed` with a dropped letter, not `said`). So the order of the bar,
    /// and which word may be typed for the writer, stays the first judge's. The second only
    /// says "I am sure of that word too", and where it would have picked another word it says
    /// nothing. Everything the first judge fixes alone is fixed as before.
    ///
    /// It also says nothing in two cases where the form may be a word spelled by ear and not a
    /// finger slip at all, which is what the first judge was trained to tell apart:
    /// - the ranker itself holds two readings about equally likely: the first candidate's score
    ///   is within `choiceListMaximumMargin` of another's, the gate's own test for "show a list"
    ///   (`said` beside `stayed` for `sayed`, `again` beside `agent` for `agen`);
    /// - another candidate sounds exactly like what was typed.
    ///
    /// Its confidence is returned as the first judge's threshold plus its own margin, because
    /// the gate compares one number with one threshold (raised for a writer who undoes fixes,
    /// which then holds for both).
    private func secondOpinion(
        on first: Int, ranked: [RankedSpellingCandidate], features: [[Double]], from model: TreeEnsembleModel
    ) -> Double? {
        guard let second = dependencies.keyboardFixModel else { return nil }
        let closest = ranked.indices.filter { $0 != first }.map { ranked[$0].candidate.score }.max() ?? -.infinity
        guard ranked[first].candidate.score - closest >= Self.leastLeadForASecondOpinion,
              !ranked.indices.contains(where: { $0 != first && ranked[$0].signals.soundsIdentical }) else { return nil }
        let probabilities = features.map { second.probability(features: $0) }
        guard let best = probabilities.indices.max(by: { probabilities[$0] < probabilities[$1] }), best == first else { return nil }
        return model.threshold + (probabilities[best] - second.threshold)
    }

    /// What the sentence adds for a first candidate the judge finds likely and not certain
    /// (`AutoFixInContext`): the judge's threshold, just reached, when the strip's language model
    /// leaves hardly any room for another candidate. Nil when it does not, or has no answer ready.
    ///
    /// Only just reached, so that a writer who undoes fixes, for whom the gate asks for more than the
    /// threshold, stops getting these first.
    private func opinionOfTheSentence(
        on word: String, candidates: [RankedSpellingCandidate], judged: Double, threshold: Double
    ) -> Double? {
        guard judged < threshold, judged >= AutoFixInContext.leastConfidence, word.count >= AutoFixInContext.fewestLetters,
              !isCapitalizedMidSentence(word), let ask = dependencies.wordLikelihoods,
              let textBefore = CurrentWordExtractor.textBeforeTrailingWord(in: precedingText),
              let likelihoods = ask(textBefore, candidates.map(\.candidate.term)) else { return nil }
        let share = AutoFixInContext.shareOfTheFirst(scores: candidates.map(\.candidate.score), likelihoods: likelihoods)
        fitByFinishedWord[word] = share
        return share >= AutoFixInContext.leastShare ? threshold : nil
    }

    /// The first candidate's share by the sentence, where it was asked for (the training record).
    func fitInSentence(_ word: String) -> Double? { fitByFinishedWord[word] }

    /// The gate's own margin for "show a list", so the two can never drift apart.
    static let leastLeadForASecondOpinion = TypoGate.Settings.baseChoiceListMaximumMargin

    /// A candidate that is one of the writer's own words keeps the capitals they write it with.
    private func inPersonalCasing(_ ranked: RankedSpellingCandidate) -> RankedSpellingCandidate {
        guard let cased = personalCasing[ranked.candidate.term.lowercased()] else { return ranked }
        return RankedSpellingCandidate(
            candidate: SpellingCandidate(term: cased, score: ranked.candidate.score),
            signals: ranked.signals
        )
    }

    /// Candidates in the spelling the writer uses (see `AmericanSpellings`). A British candidate
    /// becomes its American twin and keeps its place and evidence; if the twin was already listed
    /// lower, that entry is dropped, so the word is offered once.
    private func inPreferredSpelling(_ ranked: [RankedSpellingCandidate]) -> [RankedSpellingCandidate] {
        guard let spellings = dependencies.americanSpellings else { return ranked }
        var seen = Set<String>()
        return ranked.compactMap { entry in
            let term = spellings.american(for: entry.candidate.term) ?? entry.candidate.term
            guard seen.insert(term.lowercased()).inserted else { return nil }
            guard term != entry.candidate.term else { return entry }
            return RankedSpellingCandidate(
                candidate: SpellingCandidate(term: term, score: entry.candidate.score), signals: entry.signals
            )
        }
    }

    /// The model inputs for each candidate of a finished word ranked earlier in this cycle, in the
    /// order `rankedCandidates(forFinishedWord:)` returns them (training rows for `Tools/autofix`).
    func autoFixFeatures(_ word: String) -> [[Double]] {
        let ranked = rankedByFinishedWord[word] ?? []
        let capitalized = isCapitalizedMidSentence(word)
        return ranked.indices.map {
            AutoFixFeatures.vector(typo: word, ranked: ranked, index: $0, capitalizedMidSentence: capitalized)
        }
    }

    private var isInsideMarkedCode: Bool {
        CurrentWordExtractor.isInsideMarkedCode(precedingText, beginsMidField: dependencies.textBeginsMidField)
    }

    func rankedCandidates(forFinishedWord word: String) -> [RankedSpellingCandidate] {
        rankedByFinishedWord[word] ?? []
    }

    private func isCapitalizedMidSentence(_ word: String) -> Bool {
        guard word.first?.isUppercase == true else { return false }
        // An opening bracket is looked past, as `SentenceCapitalization.isSentenceStart` does:
        // `Done. (Dont` starts a sentence, and its capital is no sign of a name.
        let before = (CurrentWordExtractor.textBeforeTrailingWord(in: precedingText) ?? "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "(\"“‘”’)]")))
        guard let last = before.last else { return false }
        return !".!?".contains(last)
    }

    func realWordCandidates(_ word: String) -> [SpellingCandidate] {
        // A word on the writer's own list is the word they mean wherever it stands: a keep is
        // remembered for one pair of words, so without this the same question came back behind
        // every new word before it.
        guard let previousWord, let bigrams = englishBigrams(for: word),
              dependencies.isListedWord?(word) != true,
              // A text-replacement shortcut is macOS's to expand, as in `isTypo`.
              dependencies.isSystemShortcut?(word.lowercased()) != true,
              memory?.isKept(realWordKeepKey(for: word)) != true else {
            return []
        }
        if let verdict = refiner?.verdict(for: jevKey(for: word)) {
            let mapped = WordIntentVerdictMapper.candidates(from: verdict, typedWord: word, personal: [:])
            guard (mapped.typedProbability ?? 1) < 0.5 else { return [] }
            usedJevVerdict = true
            return mapped.candidates.filter { $0.score >= 0.3 }
        }
        if let known = trainedRealWordByWord[word] { return known }
        if let trained = trainedRealWordCandidates(word, previous: previousWord) {
            trainedRealWordByWord[word] = trained
            return trained
        }
        let count: (String, String) -> Int64? = { bigrams.count(first: $0, second: $1) }
        var flagged = RealWordErrorDetector.candidates(word: word, previous: previousWord, count: count)
        // The word-pair counts see one previous word and split contractions (`think it's` looks
        // rare), so the n-gram sentence model has the last word: it vetoes a flag when the typed word
        // fits the sentence, and flags on its own when an alternative clearly fits better.
        // A word the sentence model said fits is not put to the hosted judge either: its answer
        // is kept and read first on the next pass, where it could overrule the veto.
        var fitsTheSentence = false
        if let score = sentenceContextScore() {
            let verdict = RealWordErrorDetector.sentenceVerdict(word: word, score: score)
            fitsTheSentence = verdict.typedFits
            flagged = verdict.typedFits ? [] : (flagged.isEmpty ? verdict.flagged : flagged)
        }
        if flagged.isEmpty, !fitsTheSentence, refiner?.isAvailable == true {
            let suspicious = RealWordErrorDetector.candidates(
                word: word,
                previous: previousWord,
                minimumRatio: Self.jevRealWordRatio,
                count: count
            )
            if !suspicious.isEmpty {
                requestJevVerdict(typo: word, candidates: suspicious, includesTypedWord: true)
            }
        }
        return flagged
    }

    /// The trained wrong-word check for the word just finished at the caret: any real word, not only
    /// the listed confusables, judged from the words before it (nothing follows it yet, so the model's
    /// stricter caret threshold applies). Nil when the model or its inputs are unavailable, which
    /// leaves the listed-confusables rule in charge.
    private func trainedRealWordCandidates(_ word: String, previous: String) -> [SpellingCandidate]? {
        guard let model = dependencies.wrongWordModel, let threshold = model.caretThreshold,
              let sentenceScore = dependencies.sentenceContextScore,
              let sources = dependencies.symSpellCorrector.wrongWordSources() else { return nil }
        // Names are not wrong words.
        guard word != "I", !isCapitalizedMidSentence(word) else { return [] }
        let suspects = WrongWordDetector.suspects(
            for: word,
            sources: sources,
            position: WrongWordDetector.Position(
                textBefore: CurrentWordExtractor.textBeforeTrailingWord(in: precedingText) ?? "",
                previous: previous.lowercased(),
                next: nil,
                afterNext: nil,
                pairCount: { self.dependencies.bigrams?.count(first: $0, second: $1) },
                sentenceScore: sentenceScore
            ),
            model: model,
            threshold: threshold
        )
        // Scores stay in the wrong-word band (offered, never applied) like the listed-confusables rule.
        return suspects.map {
            SpellingCandidate(term: TypoCaseTransfer.applying(caseOf: word, to: $0.term), score: 0.55 + 0.25 * $0.probability)
        }
    }

    func realWordKeepKey(for word: String) -> String {
        previousWord.map { "\($0) \(word)" } ?? word
    }

    /// Asks Jev to choose, unless the local answer is already clear or there is nothing to choose.
    func requestJevVerdict(typo: String, candidates: [SpellingCandidate], includesTypedWord: Bool) {
        guard let refiner, refiner.isAvailable else { return }
        if !includesTypedWord {
            guard candidates.count > 1 else { return }
            let margin = candidates[0].score - candidates[1].score
            if candidates[0].score >= Self.confidentScore, margin >= Self.confidentMargin { return }
        }
        refiner.request(JevWordIntentRequest(
            typedWord: typo,
            textBefore: textBefore(word: typo),
            textAfter: textAfter,
            options: candidates.prefix(Self.maximumJevOptions).map { $0.term.lowercased() },
            includesTypedWord: includesTypedWord
        ))
    }

    // MARK: - Lookups

    private func jevKey(for word: String) -> WordIntentRefiner.Key {
        WordIntentRefiner.Key(word: word, textBefore: textBefore(word: word))
    }

    private func textBefore(word: String) -> String {
        CurrentWordExtractor.textBeforeTrailingWord(in: precedingText) ?? precedingText
    }

    private func language(for word: String) -> SpellingDictionaryLanguage? {
        if let cached = languageByWord[word] { return cached }
        let resolved = dependencies.languageResolver.resolve(
            precedingText: precedingText,
            currentWord: word,
            enabledLanguages: dependencies.enabledLanguages()
        )
        languageByWord[word] = resolved
        return resolved
    }

    private func sources(for word: String, isMidWord: Bool) -> SpellingCandidateSources {
        let key = "\(isMidWord)|\(word)"
        if let cached = sourcesByWord[key] { return cached }
        var resolved = language(for: word).flatMap {
            dependencies.symSpellCorrector.candidates(for: word, language: $0, includePrefixMatches: isMidWord)
        } ?? .empty
        addPersonalWords(for: word, to: &resolved)
        // How often the two halves of a possible run-together word really follow each other.
        if !resolved.splits.isEmpty, let bigrams = englishBigrams(for: word) {
            resolved.splits = resolved.splits.map { split in
                var counted = split
                counted.pairCount = bigrams.count(first: split.first, second: split.second) ?? 0
                return counted
            }
        }
        sourcesByWord[key] = resolved
        return resolved
    }

    /// The writer's own words join the dictionary's as candidates, counted like very common words:
    /// a name this writer has written twice is likelier than a dictionary word they never use
    /// (`Lindqvsit` is Lindqvist, not Lundqvist).
    private func addPersonalWords(for word: String, to sources: inout SpellingCandidateSources) {
        guard let matches = dependencies.personalWords?(word), !matches.isEmpty else { return }
        let known = Set(sources.fullWord.map(\.term))
        for match in matches where !known.contains(match.word.lowercased()) {
            let logCount = Self.personalWordBaseLogCount + Self.personalWordLogCountPerUse * Double(min(match.uses, 8))
            sources.fullWord.append(SymSpellSuggestion(
                term: match.word.lowercased(),
                distance: match.distance,
                count: Int64(pow(10, logCount))
            ))
            personalCasing[match.word.lowercased()] = match.word
        }
    }

    /// The bigram list is English, so context only applies when the word resolved to English.
    private func englishBigrams(for word: String) -> BigramContextModel? {
        guard language(for: word) == .english else { return nil }
        return dependencies.bigrams
    }

    private func contextCount(for word: String) -> ((String) -> Int64?)? {
        guard let previousWord, let bigrams = englishBigrams(for: word) else { return nil }
        return { bigrams.count(first: previousWord, second: $0) }
    }

    /// The sentence model's score for a word at the caret, the text before it read once per cycle:
    /// the ranker asks it for every candidate, and the gate ranks a word more than once.
    private func sentenceContextScore() -> ((String) -> Double)? {
        if let sentenceScorer { return sentenceScorer }
        guard let score = dependencies.sentenceContextScore else { return nil }
        guard let textBefore = CurrentWordExtractor.textBeforeTrailingWord(in: precedingText),
              textBefore.contains(where: \.isLetter) else { return nil }
        let scorer = dependencies.sentenceContextScorer?(textBefore) ?? { score(textBefore, $0) }
        sentenceScorer = scorer
        return scorer
    }

    private func personalContextCount() -> ((String) -> Int)? {
        guard let previousWord, let personal = dependencies.personalPairCount else { return nil }
        let first = previousWord.lowercased()
        return { personal(first, $0.lowercased()) }
    }
}

extension TypoGateInputs {
    /// The trained wrong-word check, when its model, the dictionary index, and the n-gram table are
    /// all available. A pairing the writer chose to keep (`memory.isKept("their house")`, the same key
    /// the caret-level check records) is never flagged again.
    static func wrongWordCheck(
        dependencies: SpellingEngineDependencies
    ) -> ((_ word: String, _ place: LocalSentenceProofreader.WordPlace) -> [String])? {
        guard let model = dependencies.wrongWordModel, let sentenceScore = dependencies.sentenceContextScore,
              let sources = dependencies.symSpellCorrector.wrongWordSources() else { return nil }
        return { word, place in
            if let previous = place.previous, dependencies.memory?.isKept("\(previous) \(word)") == true { return [] }
            guard dependencies.memory?.isKept(word) != true else { return [] }
            return WrongWordDetector.suspects(
                for: word,
                sources: sources,
                position: WrongWordDetector.Position(
                    textBefore: place.textBefore,
                    previous: place.previous?.lowercased(),
                    next: place.next?.lowercased(),
                    afterNext: place.afterNext?.lowercased(),
                    pairCount: { dependencies.bigrams?.count(first: $0, second: $1) },
                    sentenceScore: sentenceScore
                ),
                model: model
            ).map(\.term)
        }
    }

    /// A leftover typo is only worth a suggestion when its best fix scores at least this well.
    static let sentenceSuggestionMinimumScore = 0.9

    /// The sentence pass's view of the same engine: a word elsewhere in the sentence is judged exactly
    /// as if the caret were right after it, so the tiers match what the writer sees while typing.
    static func sentenceChecks(
        dependencies: SpellingEngineDependencies,
        settings: TypoGate.Settings
    ) -> LocalSentenceProofreader.Checks {
        LocalSentenceProofreader.Checks(
            isTypo: { word in
                TypoGateInputs(dependencies: dependencies, precedingText: word + " ", textAfter: "").isTypo(word)
            },
            fix: { word, textBefore in
                let inputs = TypoGateInputs(dependencies: dependencies, precedingText: textBefore + word + " ", textAfter: "")
                let ranked = inputs.candidates(word, isMidWord: false)
                guard let top = ranked.first, top.score >= sentenceSuggestionMinimumScore else { return nil }
                let margin = ranked.count > 1 ? top.score - ranked[1].score : top.score
                let isCertain = TypoGate.isCertain(
                    top: top,
                    margin: margin,
                    confidence: inputs.autoFixConfidence(word),
                    settings: settings
                )
                return (ranked.prefix(3).map(\.term), isCertain)
            },
            pairCount: { first, second in dependencies.bigrams?.count(first: first, second: second) },
            sentenceScore: dependencies.sentenceContextScore,
            wrongWord: wrongWordCheck(dependencies: dependencies)
        )
    }
}
