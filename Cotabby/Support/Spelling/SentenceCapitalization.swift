import Foundation

/// File overview:
/// The iPhone-style capitalization Cotabby applies as each word is finished: the first word of a
/// sentence (`hello` → `Hello`), and the pronoun `I` wherever it appears (`i`, `i'm`, `i've` →
/// `I`, `I'm`, `I've`). It edits only the word just finished, so it rides the same trailing-word
/// replacement as a typo fix and never rewrites earlier text.
///
/// A capital is only added to an ordinary word. A command or a term whose real name is lowercase
/// (`kubectl`, `node-gyp`, `pwd`) is often the first thing on a line, and capitalizing it changes
/// text the writer typed correctly, which costs far more than a sentence that starts without its
/// capital. So a joined or code-like token is never capitalized, and the caller can name further
/// words to leave alone (the software terms and the writer's own words; see
/// `TypoGateInputs.capitalizingIfNeeded`).
nonisolated enum SentenceCapitalization {
    /// Words that end in a period without ending a sentence, with the forms written without their
    /// inner dots (`eg.`, `ie.`).
    ///
    /// This must hold every abbreviation in `SentenceBoundaryClassifier`, which answers the same
    /// question for phrase acceptance: a period that does not end a sentence there must not start
    /// one here. The two lists are separate only because that file is not compiled into the
    /// `cotabby-spell` tool, so an abbreviation added there has to be added here as well;
    /// `SentenceProofreadingTests` pins the ones it has today.
    static let abbreviations: Set<String> = [
        "e.g.", "i.e.", "eg.", "ie.", "etc.", "vs.", "cf.", "ex.", "al.", "min.", "max.",
        "mr.", "mrs.", "ms.", "dr.", "st.", "jr.", "sr.", "prof.",
        "approx.", "no.", "fig.", "inc.", "ltd.", "co.", "dept.", "est.", "a.m.", "p.m."
    ]

    /// Names of commands a software engineer types first on a line (`ls -la`, `pwd`, `kubectl get
    /// pods`). They are only ever written in lowercase, and a capital turns them into something
    /// that is not the command (`Ls`, `Pwd`). Only names that are not also ordinary English words:
    /// `make`, `cat`, `echo` and `touch` start real sentences far more often than command lines.
    static let commandNames: Set<String> = [
        "ls", "pwd", "cd", "mv", "cp", "rm", "ln", "df", "du", "ps", "awk", "sed", "grep", "git", "npm", "npx",
        "pnpm", "pip", "uv", "brew", "ssh", "scp", "sudo", "chmod", "chown", "mkdir", "rmdir", "kubectl",
        "docker", "cargo", "tar", "vim", "tmux", "jq", "psql", "rsync", "wget", "xargs", "gh", "ffmpeg"
    ]

    /// The capitalized form of `word` given the text before it, or nil when it should stay as typed.
    /// - Parameters:
    ///   - textBefore: everything before `word` (not including it).
    ///   - isLeftAsTyped: whether a lowercase word is right as it stands even where a sentence
    ///     starts. Not asked about the pronoun `I`, which is capitalized everywhere.
    static func capitalized(
        _ word: String,
        textBefore: String,
        isLeftAsTyped: (String) -> Bool = { _ in false }
    ) -> String? {
        // `ﬁ` (one character in text copied from a PDF) and `ß` have a capital of two letters. A
        // writer who sees `FIne` sees a word Cotabby broke.
        guard let first = word.first, first.isLowercase, first.uppercased().count == 1 else { return nil }
        let lowered = word.lowercased()
        if lowered == "i" || lowered.hasPrefix("i'") || lowered.hasPrefix("i’") {
            return "I" + word.dropFirst()
        }
        // Mixed-case tokens (iPhone, eBay) are names, not sentence starts to fix.
        guard !word.dropFirst().contains(where: \.isUppercase), !isCodeLike(word),
              isSentenceStart(textBefore), !isLeftAsTyped(word) else { return nil }
        return first.uppercased() + word.dropFirst()
    }

    /// A lone `i` that numbers a list (`(i)`, `[i]`, `i)` or `i.` as the first thing on a line) is no
    /// pronoun, as `WordToken.isProse` already reads it for the finished sentence.
    static func isListMarker(_ word: String, closedBy punctuation: String, textBefore: String) -> Bool {
        guard word.lowercased() == "i", let closer = punctuation.first else { return false }
        let startsItsLine = textBefore.reversed().prefix { !$0.isNewline }.allSatisfy(\.isWhitespace)
        switch closer {
        case ")", "]": return startsItsLine || textBefore.last == "(" || textBefore.last == "["
        case ".": return startsItsLine
        default: return false
        }
    }

    /// A token joined by `-`, `.`, `/` or `_`, or with a digit in it: a package, a path, a flag or an
    /// identifier (`node-gyp`, `k-means`, `utf8`) far more often than an ordinary word.
    static func isCodeLike(_ word: String) -> Bool {
        word.contains { "-./_".contains($0) || $0.isNumber }
    }

    /// How much of the end of the text `isSentenceStart` reads: the spaces, quotes and brackets
    /// in front of the word, the mark before them and the token that mark ends. It runs at every
    /// finished lowercase word, and reading the whole field cost 3.5 ms at the end of a long
    /// document, where the answer is always in the last few dozen characters.
    private static let endOfTextWindow = 64

    static func isSentenceStart(_ textBefore: String) -> Bool {
        let window = textBefore.suffix(endOfTextWindow)
        // The window is enough once the token before the closing marks starts inside it (a space
        // or a line break comes before it). Otherwise (a run of marks or one long token) the
        // whole text is read, as it always was.
        let beforeClosingMarks = window.reversed().drop { " \t(“‘\"'”’)]".contains($0) }
        guard window.startIndex == textBefore.startIndex || beforeClosingMarks.contains(where: \.isWhitespace) else {
            return endsASentence(textBefore[...])
        }
        return endsASentence(window)
    }

    private static func endsASentence(_ textBefore: Substring) -> Bool {
        // An opening bracket right in front of the word is looked past like a space: `Done. (teh`
        // starts a sentence as much as `Done. teh` does.
        // An opening curly quote likewise. (The straight one is taken off below, where it is
        // also the closing one.)
        let trimmedSpaces = textBefore.reversed().drop { $0 == " " || $0 == "\t" || $0 == "(" || $0 == "“" || $0 == "‘" }
        guard let last = trimmedSpaces.first else { return true }
        if last.isNewline { return true }
        // A quote with a space after it closes what was quoted, and the sentence around it goes
        // on: `"Why?" he asked`, `it says "not found." and exits`. The word after it was given a
        // capital the writer then had to take back. (A quote right in front of the word opens.)
        if "\"'”’".contains(last), textBefore.last?.isWhitespace == true { return false }
        var tail = String(trimmedSpaces.reversed())
        // Closing quotes and brackets can follow the terminal mark: `He left." then`. A space
        // goes with them: a straight quote that opens the next sentence (`He left. "then`) has
        // one in front of it, and stopped there the word got no capital and a slip in it no fix.
        while let character = tail.last, "\"'”’)] ".contains(character) { tail.removeLast() }
        guard let terminal = tail.last, ".!?".contains(terminal) else { return false }
        // Dots that trail off end no sentence, unless a question or exclamation mark stands in
        // front of them (`Really?..`), which did: the strip offers a capital there as well.
        if tail.hasSuffix("..") {
            return tail.reversed().drop { $0 == "." }.first.map { "!?".contains($0) } ?? false
        }
        guard terminal == "." else { return true }
        // `(vs.` and `"e.g.` are the abbreviation behind an opening mark, as the strip reads
        // them (`NextWordPredictor.abbreviationStart`). Read with the mark, `(vs.` was no
        // abbreviation, and the word after it got a capital in the middle of the sentence.
        let lastToken = tail.split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
        let word = lastToken.drop { !$0.isLetter && !$0.isNumber }
        if abbreviations.contains(String(word)) { return false }
        // A number before the full stop ends a sentence (`It costs 5.`) or numbers a list item
        // (`1. `), and the word after it starts one either way, as the strip reads it. The rule
        // for initials below counts letters, and a number has none.
        let number = word.dropLast()
        if number.first?.isNumber == true, number.allSatisfy({ $0.isNumber || $0 == "." }) { return true }
        // Initials and dotted acronyms: `J.`, `U.S.`
        let letters = word.filter(\.isLetter)
        return letters.count > 1 && !word.dropLast().contains(".")
    }
}
