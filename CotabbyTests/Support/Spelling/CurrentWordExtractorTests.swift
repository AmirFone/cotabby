import XCTest
@testable import Cotabby

final class CurrentWordExtractorTests: XCTestCase {
    func test_extractsTrailingWordAtCaret() {
        let result = CurrentWordExtractor.extract(from: "hi my nmae")
        XCTAssertEqual(result?.word, "nmae")
        XCTAssertEqual(result?.characterCount, 4)
    }

    func test_returnsNilWhenCaretFollowsWhitespace() {
        // A trailing space means there is no "current word" the caret sits inside.
        XCTAssertNil(CurrentWordExtractor.extract(from: "hi my nmae "))
    }

    func test_returnsNilForEmptyText() {
        XCTAssertNil(CurrentWordExtractor.extract(from: ""))
    }

    func test_returnsNilForSingleCharacterWord() {
        // Single-letter tokens are too noisy to act on.
        XCTAssertNil(CurrentWordExtractor.extract(from: "a"))
        XCTAssertNil(CurrentWordExtractor.extract(from: "I am a"))
    }

    func test_rejectsAllCapsAcronyms() {
        XCTAssertNil(CurrentWordExtractor.extract(from: "ship via HTTP"))
        XCTAssertNil(CurrentWordExtractor.extract(from: "parse JSON"))
    }

    func test_rejectsTokensWithDigits() {
        XCTAssertNil(CurrentWordExtractor.extract(from: "build v2"))
        XCTAssertNil(CurrentWordExtractor.extract(from: "room 101a"))
    }

    func test_rejectsCodeLikeTokens() {
        XCTAssertNil(CurrentWordExtractor.extract(from: "open https://example.com"))
        XCTAssertNil(CurrentWordExtractor.extract(from: "call user_name"))
        XCTAssertNil(CurrentWordExtractor.extract(from: "ping @jacob"))
        XCTAssertNil(CurrentWordExtractor.extract(from: "the file.swift"))
    }

    // MARK: - Words joined by a dot, a slash or a hyphen

    func test_wordAfterADotOrSlash_isTheCurrentWord_andMarkedJoined() {
        // #given a table name written the way it is said, and two words joined by a slash
        let afterDot = CurrentWordExtractor.extract(from: "sql table name is users.nmae")
        let afterSlash = CurrentWordExtractor.extract(from: "it is read/wriet")
        let deeper = CurrentWordExtractor.extract(from: "use schema.table.colum")

        // #then the word at the caret is the last one, flagged so that nothing is changed unasked
        XCTAssertEqual(afterDot, .init(word: "nmae", characterCount: 4, isJoined: true))
        XCTAssertEqual(afterSlash?.word, "wriet")
        XCTAssertEqual(afterSlash?.isJoined, true)
        XCTAssertEqual(deeper?.word, "colum")
    }

    func test_hyphenatedWord_staysWhole() {
        // The dictionary knows hyphenated words, so `well-knwon` is looked up as one.
        let result = CurrentWordExtractor.extract(from: "a well-knwon")

        XCTAssertEqual(result?.word, "well-knwon")
        XCTAssertEqual(result?.isJoined, false)
    }

    func test_wordFollowedByASlashOrHyphen_isStillTheTrailingWord() {
        // #given a word finished by a mark, not a space
        let slash = CurrentWordExtractor.extractTrailingWord(from: "did you recieve/")
        let hyphen = CurrentWordExtractor.extractTrailingWord(from: "I saw teh-")

        // #then it is checked like a word before a comma, and the mark is kept aside
        XCTAssertEqual(slash?.result.word, "recieve")
        XCTAssertEqual(slash?.trailingPunctuation, "/")
        XCTAssertEqual(hyphen?.result.word, "teh")
        XCTAssertEqual(hyphen?.trailingPunctuation, "-")
    }

    func test_addressesPathsFileNamesAndVersions_areNotJoinedWords() {
        for text in [
            "see example.com", "see www.exmaple.org", "open notes.txt", "the file.swift", "go to src/main/jva",
            "path /usr/lcal", "in ~/Desktop/fiel", "mail jo@exmaple.com", "version v1.2.x", "open https://exmaple.com/abuot",
            "two dots..teh", "call user_name.frist",
        ] {
            XCTAssertNil(CurrentWordExtractor.extract(from: text), text)
        }
    }

    func test_joinedWords_openEnd_isOnlyAcceptedWhenAsked() {
        XCTAssertNil(CurrentWordExtractor.joinedWords(in: "read/"))
        XCTAssertEqual(CurrentWordExtractor.joinedWords(in: "read/", allowingOpenEnd: true)?.map(String.init), ["read", ""])
        XCTAssertEqual(CurrentWordExtractor.joinedWords(in: "users.name")?.map(String.init), ["users", "name"])
    }

    func test_typoReplacement_ofAJoinedWord_touchesOnlyThatWord() {
        // #given the fix for the word after the dot, accepted with the caret still against it
        let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: "table is users.nmae", expectedTypo: "nmae", correctedWord: "name", requiresTrailingSpace: false
        )

        // #then only its four letters are retyped; `users.` is not deleted
        XCTAssertEqual(replacement, TypoCorrectionReplacement(backspaceCount: 4, replacementText: "name"))
    }

    func test_typoReplacement_beforeTwoHyphens_isRefused() {
        // #given a slip followed by two hyphens, which a field that makes dashes holds as one
        // character while a read a moment early still shows two
        let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: "to teh-- ", expectedTypo: "teh", correctedWord: "the", requiresTrailingSpace: true
        )

        // #then nothing is typed: one Backspace too many would take the space before the word
        XCTAssertNil(replacement)
        XCTAssertNotNil(TypoCorrectionReplacementPlanner.plan(
            precedingText: "to teh- ", expectedTypo: "teh", correctedWord: "the", requiresTrailingSpace: true
        ))
    }

    func test_wordBeforeTwoHyphens_isNotAWordToCheck() {
        // #then no fix is offered that could not be typed (see the planner's refusal above)
        XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "I went teh--"))
        XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "I went teh-- "))
        XCTAssertNotNil(CurrentWordExtractor.extractTrailingWord(from: "I went teh- "))
    }

    func test_identifiersWithACapitalInside_areNotWords() {
        // #given names from code, one of them misspelled
        for text in ["call getUserName", "set isEnabeld", "the myVarNmae", "use parseHTTPResponse"] {
            XCTAssertNil(CurrentWordExtractor.extract(from: text), text)
        }
        // #then a Shift slip and a name that starts lowercase are still words to look at
        XCTAssertEqual(CurrentWordExtractor.extract(from: "the kKing")?.word, "kKing")
        XCTAssertEqual(CurrentWordExtractor.extract(from: "my iPhone")?.word, "iPhone")
        XCTAssertEqual(CurrentWordExtractor.extract(from: "ask Priyanka")?.word, "Priyanka")
    }

    func test_typoReplacement_alwaysProducesExactlyTheTextItClaims() {
        // #given many fields built from parts: something before, a slip, what follows it
        let befores = ["", "I saw ", "Well, ", "table is users.", "it is read/", "a well-known ", "naïve café and ", "line one\nand "]
        let slips = [("teh", "the"), ("recieve", "receive"), ("Wich", "Which"), ("dont", "don't"), ("nextdoor", "next door")]
        let tails = ["", " ", ",", ", ", ".", "! ", "?\"", "/", "-", ") "]
        var checked = 0

        for before in befores {
            for (slip, fix) in slips {
                for tail in tails {
                    let field = before + slip + tail
                    // #when a replacement is planned for the slip at the caret
                    guard let plan = TypoCorrectionReplacementPlanner.plan(
                        precedingText: field, expectedTypo: slip, correctedWord: fix, requiresTrailingSpace: false
                    ) else { continue }
                    XCTAssertLessThanOrEqual(plan.backspaceCount, field.count, field)
                    // One Backspace removes one character of these fields (none has a cluster of
                    // several scalars in the deleted run), so the field after the keys is this.
                    let kept = String(field.dropLast(plan.backspaceCount))

                    // #then deleting and retyping gives the same field with only the slip changed
                    XCTAssertEqual(kept + plan.replacementText, before + fix + tail, field)
                    // #and nothing before the slip is ever deleted
                    XCTAssertEqual(kept, before, field)
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 200)
    }

    func test_typoReplacement_isRefusedWhenTheFieldNoLongerEndsInTheSlip() {
        for field in ["I saw the ", "I saw teh cat", "I saw teh  ", "I saw tehx ", ""] {
            XCTAssertNil(
                TypoCorrectionReplacementPlanner.plan(precedingText: field, expectedTypo: "teh", correctedWord: "the", requiresTrailingSpace: false),
                field
            )
        }
    }

    func test_acceptsMixedCaseNaturalWord() {
        XCTAssertEqual(CurrentWordExtractor.extract(from: "fix teh")?.word, "teh")
        // Leading-capital natural words are fine; only ALL-caps tokens are rejected.
        XCTAssertEqual(CurrentWordExtractor.extract(from: "say Teh")?.word, "Teh")
    }

    func test_characterCountIsGraphemeCount() {
        // Accented letters that compose to a single grapheme count as one deletable character.
        let result = CurrentWordExtractor.extract(from: "a cafz")
        XCTAssertEqual(result?.word, "cafz")
        XCTAssertEqual(result?.characterCount, 4)
    }

    // MARK: - Tolerant trailing-space extraction

    func test_trailingWord_noSpaceMatchesStrictExtraction() {
        let extracted = CurrentWordExtractor.extractTrailingWord(from: "hi my nmae")
        XCTAssertEqual(extracted?.result.word, "nmae")
        XCTAssertEqual(extracted?.trailingSpaceCount, 0)
    }

    func test_trailingWord_toleratesOneTrailingSpace() {
        let extracted = CurrentWordExtractor.extractTrailingWord(from: "hi my nmae ")
        XCTAssertEqual(extracted?.result.word, "nmae")
        XCTAssertEqual(extracted?.trailingSpaceCount, 1)
    }

    func test_trailingWord_rejectsTwoTrailingSpaces() {
        XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "hi my nmae  "))
    }

    func test_trailingWord_rejectsTrailingTabOrNewline() {
        XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "hi my nmae\t"))
        XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "hi my nmae\n"))
    }

    func test_trailingWord_rejectsImplausibleWordEvenWithSpace() {
        XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "open https://example.com "))
    }

    func test_trailingWord_toleratesOneNonBreakingSpace_andKeepsWhichOne() {
        // #given the spaces a host can store in place of a plain one (Chromium ends a line with U+00A0)
        for space in ["\u{00A0}", "\u{202F}", "\u{2007}"] {
            // #when a word is followed by exactly one of them
            let extracted = CurrentWordExtractor.extractTrailingWord(from: "I saw teh" + space)

            // #then the word is found and the space is remembered as typed
            XCTAssertEqual(
                extracted,
                CurrentWordExtractor.TrailingWord(
                    result: .init(word: "teh", characterCount: 3), trailingSpace: space, trailingPunctuation: ""
                ),
                space.unicodeScalars.map { String($0.value, radix: 16) }.joined()
            )
        }
    }

    func test_trailingWord_rejectsASecondSpaceOfAnyKind() {
        // #given two spaces after the word, in each mix of plain and non-breaking
        for tail in ["\u{00A0}\u{00A0}", " \u{00A0}", "\u{00A0} "] {
            // #then the writer has moved on, as with two plain spaces
            XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "I saw teh" + tail), tail.debugDescription)
        }
    }

    func test_trailingWord_rejectsOtherWideSpaces() {
        // A thin space or an ideographic space is typography or another script, not the Space key.
        for space in ["\u{2009}", "\u{3000}"] {
            XCTAssertNil(CurrentWordExtractor.extractTrailingWord(from: "I saw teh" + space), space.debugDescription)
        }
    }


    func test_wordAgainstALongDash_isTheWord() {
        // #given a clause opened by a long dash with no space, and a word a dash follows
        // #then the word at the caret is the one after the dash, and a dash ends a word
        XCTAssertEqual(CurrentWordExtractor.extract(from: "it was done\u{2014}teh")?.word, "teh")
        XCTAssertEqual(CurrentWordExtractor.extractTrailingWord(from: "we saw teh\u{2014}")?.result.word, "teh")
    }

    func test_wordBeforeTheTrailingWord_doesNotReachAcrossAMentionChip() {
        // #given a mention chip glued to the word before the one being typed, and one glued to
        // the word being typed
        // #then the chip is a boundary: the word after it is itself, and nothing is read across it
        XCTAssertEqual(CurrentWordExtractor.wordBeforeTrailingWord(in: "ask \u{FFFC}about teh"), "about")
        XCTAssertNil(CurrentWordExtractor.wordBeforeTrailingWord(in: "see \u{FFFC}teh"))
    }

    func test_wordBehindAnOpeningBracket_isTheWord() {
        // #given a word typed straight after an opening bracket
        // #then it is checked as that word, and the bracket is not counted among its letters
        XCTAssertEqual(CurrentWordExtractor.extract(from: "He said (teh"), .init(word: "teh", characterCount: 3))
        XCTAssertEqual(CurrentWordExtractor.extractTrailingWord(from: "see (teh) ")?.result.word, "teh")
        // #and code is still code, and a word in quotes keeps its quote, which no check then
        // reads as a misspelled word: it may be quoted for its spelling
        XCTAssertNil(CurrentWordExtractor.extract(from: "print(teh"))
        XCTAssertEqual(CurrentWordExtractor.extract(from: "it is called \"adress")?.word, "\"adress")
    }

    func test_firstWordOfAnOpenQuotation_isTheWord() {
        // #given a slip typed right after an opening quote and finished with a space
        let finished = CurrentWordExtractor.extractTrailingWord(from: "she said “recieve ")

        // #then it is checked as that word, the quote not counted among its letters
        XCTAssertEqual(finished?.result, .init(word: "recieve", characterCount: 7))
    }

    func test_wordQuotedForItsSpelling_keepsItsQuote() {
        // #given a word in quotes that close right after it
        let quoted = CurrentWordExtractor.extractTrailingWord(from: "it is called \"adress\" ")

        // #then the quote stays with it, so no check reads it as a slip
        XCTAssertEqual(quoted?.result.word, "\"adress")
    }

    func test_fixOfTheFirstWordOfAQuotation_leavesTheQuote() {
        // #given a slip right after an opening quote, finished with a space
        let plan = TypoCorrectionReplacementPlanner.plan(
            precedingText: "she said “recieve ", expectedTypo: "recieve", correctedWord: "receive", requiresTrailingSpace: true
        )

        // #then only the word and its space are retyped
        XCTAssertEqual(plan, TypoCorrectionReplacement(backspaceCount: 8, replacementText: "receive "))
    }

    func test_fixOfAWordInBrackets_leavesBothBracketsWhereTheyAre() {
        // #given a misspelled word in brackets, finished with a space
        let plan = TypoCorrectionReplacementPlanner.plan(
            precedingText: "see (teh) ", expectedTypo: "teh", correctedWord: "the", requiresTrailingSpace: true
        )

        // #then the word, the closing bracket and the space are retyped, and nothing before them
        XCTAssertEqual(plan, TypoCorrectionReplacement(backspaceCount: 5, replacementText: "the) "))
    }

    func test_wordBeforeTrailingWord_writesACurledApostropheTheWayTheTablesDo() {
        XCTAssertEqual(CurrentWordExtractor.wordBeforeTrailingWord(in: "I don’t no "), "don't")
    }

    func test_wordBeforeTrailingWord_skipsANonBreakingSpaceAfterTheWord() {
        // #given a finished word whose space is non-breaking
        let previous = CurrentWordExtractor.wordBeforeTrailingWord(in: "I saw teh\u{00A0}")

        // #then the left context is the word before it, not the word itself
        XCTAssertEqual(previous, "saw")
    }

    // MARK: - Backspace counting

    func test_backspaceCount_isOnePerCharacterForSingleScalars() {
        // `é` precomposed and a lone emoji are one scalar each; the emoji is two UTF-16 units.
        XCTAssertEqual(BackspaceKeyCount.deleting("caf\u{E9} 😀, ok "), 11)
    }

    func test_backspaceCount_isOneForEachEmojiSequence() {
        // #given a skin tone, a flag, a family, a profession with a skin tone, a heart with its
        // variation selector, a keycap and a subdivision flag (2 to 14 UTF-16 units each)
        let sequences = ["👍🏽", "🇺🇸", "👨‍👩‍👧‍👦", "👩🏽‍💻", "❤️", "1️⃣", "🏴󠁧󠁢󠁥󠁮󠁧󠁿"]

        // #then each takes one key, as measured in AppKit and Chromium
        XCTAssertEqual(sequences.map { BackspaceKeyCount.deleting($0) }, [Int?](repeating: 1, count: sequences.count))
    }

    func test_backspaceCount_isUnknownWhereHostsDisagree() {
        // #given a decomposed accent, decomposed Hangul, Thai, Devanagari, a digit with an accent
        // and a Windows line ending: each is one `Character` but not one key everywhere
        let clusters = ["e\u{301}", "\u{1112}\u{1161}\u{11AB}", "\u{0E01}\u{0E35}\u{0E48}", "\u{0915}\u{094D}\u{0937}\u{093F}", "1\u{301}", "\r\n"]

        // #then no count is given, so the caller makes no edit
        XCTAssertEqual(clusters.map { BackspaceKeyCount.deleting("ab" + $0) }, [Int?](repeating: nil, count: clusters.count))
    }

    // MARK: - Typo replacement planning

    func test_typoReplacement_preservesCommittedSpaceAndCountsItsBackspace() {
        let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: "hi my nmae ",
            expectedTypo: "nmae",
            correctedWord: "name",
            requiresTrailingSpace: true
        )

        XCTAssertEqual(
            replacement,
            TypoCorrectionReplacement(backspaceCount: 5, replacementText: "name ")
        )
    }

    func test_typoReplacement_rejectsAutomaticFixBeforeSpace() {
        XCTAssertNil(
            TypoCorrectionReplacementPlanner.plan(
                precedingText: "hi my nmae",
                expectedTypo: "nmae",
                correctedWord: "name",
                requiresTrailingSpace: true
            )
        )
    }

    func test_typoReplacement_rejectsChangedTrailingWord() {
        XCTAssertNil(
            TypoCorrectionReplacementPlanner.plan(
                precedingText: "hi my names ",
                expectedTypo: "nmae",
                correctedWord: "name",
                requiresTrailingSpace: false
            )
        )
    }

    func test_typoReplacement_keepsTheKindOfSpaceThatWasThere() {
        // #given a slip finished with a non-breaking space
        let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: "I saw teh\u{00A0}", expectedTypo: "teh", correctedWord: "the", requiresTrailingSpace: true
        )

        // #then the same space is typed back after the fix, not a plain one
        XCTAssertEqual(replacement, TypoCorrectionReplacement(backspaceCount: 4, replacementText: "the\u{00A0}"))
    }

    func test_typoReplacement_afterAnEmoji_deletesOnlyTheWord() {
        // #given a slip right after an emoji sequence, which the deleted run does not include
        let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: "👍🏽 teh ", expectedTypo: "teh", correctedWord: "the", requiresTrailingSpace: true
        )

        // #then the count covers the word and its space only
        XCTAssertEqual(replacement, TypoCorrectionReplacement(backspaceCount: 4, replacementText: "the "))
    }

    func test_typoReplacement_isRefusedForAWordWithADecomposedAccent() {
        // #given a slip holding `e` + U+0301: 8 UTF-16 units, 7 characters, and a host-dependent
        // number of Backspace keys (7 in AppKit, 8 in Chromium)
        let slip = "recie\u{301}ve"

        // #when its fix is planned
        let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: "I will " + slip + " ", expectedTypo: slip, correctedWord: "receive", requiresTrailingSpace: true
        )

        // #then nothing is edited rather than risk the space before the word or a stray letter
        XCTAssertNil(replacement)
    }

    func test_typoReplacement_countsTheFieldsOwnScalars_notTheExpectedWords() {
        // #given the word remembered precomposed while the field holds it decomposed; the two
        // compare equal as strings
        let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: "at the cafe\u{301}", expectedTypo: "caf\u{E9}", correctedWord: "cafe", requiresTrailingSpace: false
        )

        // #then the field's form decides, and it is the one with no safe count
        XCTAssertNil(replacement)
    }

    // MARK: - The part of a compound being typed

    func test_partBeingTyped_isTheLettersAfterTheLastHyphen() {
        XCTAssertEqual(CurrentWordExtractor.partBeingTyped(of: "well-kn"), "kn")
        XCTAssertEqual(CurrentWordExtractor.partBeingTyped(of: "state-of-the-a"), "a")
    }

    func test_partBeingTyped_ofAWordWithNoHyphen_isTheWord() {
        XCTAssertEqual(CurrentWordExtractor.partBeingTyped(of: "known"), "known")
    }

    // MARK: - Code marked with backticks

    func test_isInsideMarkedCode_afterAnOpenInlineSpan_isTrue() {
        // #given a command begun in backticks on the current line
        let text = "Run `git comit "

        // #when / #then the caret is in code
        XCTAssertTrue(CurrentWordExtractor.isInsideMarkedCode(text))
    }

    func test_isInsideMarkedCode_afterAClosedInlineSpan_isFalse() {
        // #given a span closed before the word at the caret
        let text = "Run `git commit` and recieve "

        // #when / #then the caret is back in prose
        XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode(text))
    }

    func test_isInsideMarkedCode_anOpenSpanOnAnEarlierLine_doesNotCarryOver() {
        // #given a stray backtick on the line before
        let text = "It is a `typo\nThen we recieve "

        // #when / #then only the current line's backticks count for an inline span
        XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode(text))
    }

    func test_isInsideMarkedCode_insideAnOpenFencedBlock_isTrue() {
        // #given a fenced block opened and not yet closed
        let text = "Try this:\n```\ngit comit "

        // #when / #then the caret is in code
        XCTAssertTrue(CurrentWordExtractor.isInsideMarkedCode(text))
    }

    func test_isInsideMarkedCode_afterAClosedFencedBlock_isFalse() {
        // #given a fenced block that was closed on an earlier line
        let text = "Try this:\n```\ngit commit\n```\nThen recieve "

        // #when / #then the caret is back in prose
        XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode(text))
    }

    func test_isInsideMarkedCode_aSpanInThreeBackticksOnOneLine_opensNoBlock() {
        // #given a line that is one span, closed where it ends
        let text = "```git commit```\nThen recieve "

        // #when / #then the next line is prose
        XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode(text))
    }

    func test_isInsideMarkedCode_aFenceWithALanguage_opensABlockEvenAfterAStrayFence() {
        // #given a fence nobody closed and a block opened after it
        let text = "```\nNotes\n\n```swift\nlet totl "

        // #when / #then the caret is in code
        XCTAssertTrue(CurrentWordExtractor.isInsideMarkedCode(text))
    }

    /// Pages of Markdown with code blocks, cut at every line as a long field is cut.
    func test_isInsideMarkedCode_whereverALongTextIsCut_tellsProseFromCode() {
        for opening in ["```", "```json", "  ```"] {
            // #given a page whose blocks stand between empty lines, and a caret after it or in it
            let step = "Run this and read the result:\n\n\(opening)\nnpm run build\n\nconst total = 4;\n```\n\n"
            let page = String(repeating: step, count: 80)
            let lines = step.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
            for cut in lines.indices {
                let start = lines[..<cut].reduce(0) { $0 + $1.count + 1 }
                let rest = String(page.dropFirst(start))

                // #when / #then prose below is prose, and an open block is code
                XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode(rest + "Then recieve ", beginsMidField: true), "\(opening) cut at line \(cut)")
                XCTAssertTrue(CurrentWordExtractor.isInsideMarkedCode(rest + "\(opening)\ngit comit ", beginsMidField: true), "\(opening) cut at line \(cut)")
            }
        }
    }

    func test_isInsideMarkedCode_longTextReadWhole_countsFromItsBeginning() {
        // #given blocks with an empty line at their end or start, in a text longer than the smaller window
        let log = String(repeating: "worker 4 finished in 12 ms\n", count: 180)
        XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode("The log:\n```\n\(log)\n```\nWe recieve "))
        XCTAssertTrue(CurrentWordExtractor.isInsideMarkedCode("The log:\n```\n\(log)\n```\nand\n```\ngit comit "))
        XCTAssertTrue(CurrentWordExtractor.isInsideMarkedCode("The log:\n```\n\n\(log)git comit "))
    }

    func test_isInsideMarkedCode_belowAPasteTooLongToBeReadWhole_isProse() {
        // #given the end of a fenced paste whose beginning was not read, with no empty line around the fence
        let rows = String(repeating: "    \"status\": \"active\",\n", count: 300) + "}\n"
        XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode(rows + "```\nCan you recieve ", beginsMidField: true))
        // #and the same fence below a line that leads up to a block
        let prose = String(repeating: "We went over the plan again today.\n", count: 300)
        XCTAssertTrue(CurrentWordExtractor.isInsideMarkedCode(prose + "Here it is:\n```\ngit comit ", beginsMidField: true))
    }

    func test_isInsideMarkedCode_proseTypedBehindTheClosingFence_isProse() {
        for behind in [" Can you tell me why we recieve ", ".\nWe recieve ", " and wait for it.\nWe recieve "] {
            XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode("Look:\n```\nnpm run build\n```" + behind), behind)
        }
        XCTAssertTrue(CurrentWordExtractor.isInsideMarkedCode("Look:\n```swift \nlet comit "))
    }

    func test_isInsideMarkedCode_textWithNoBackticks_isFalse() {
        XCTAssertFalse(CurrentWordExtractor.isInsideMarkedCode("We recieve the notes "))
    }

    func test_planBehindTheNextWord_onlyForAFewLettersOnTheSameLine() {
        let cases: [(text: String, typed: String?)] = [
            ("I think wich ho", "which ho"), ("I think wich, ho", "which, ho"), ("(wich ho", "which ho"), ("wich a b", "which a b"),
            // Inside another word, joined to it, on the line above, too far back, or a dash of unknown length.
            ("sandwich ho", nil), ("a-wich ho", nil), ("wichever ho", nil), ("wich\nho", nil), ("wich and then the", nil), ("wich -- h", nil),
            // Nothing begun yet: that is the plan for the word at the caret.
            ("I think wich", nil), ("no such word", nil)
        ]
        for (text, typed) in cases {
            // #when
            let plan = TypoCorrectionReplacementPlanner.planBehindTheNextWord(precedingText: text, expectedTypo: "wich", correctedWord: "which")
            // #then
            XCTAssertEqual(plan?.replacementText, typed, text)
        }
    }

    func test_aMissedSpaceAfterAComma_readsTheWordBehindTheMark() {
        // #then the word at the caret is the one after the mark, joined to what is before it
        for (text, word) in [("was,from", "from"), ("great,thnaks", "thnaks"), ("ok;recieve", "recieve"), ("what?then", "then"), ("no!dont", "dont")] {
            let result = CurrentWordExtractor.extract(from: text)
            XCTAssertEqual(result?.word, word, text)
            XCTAssertEqual(result?.isJoined, true, text)
        }
        // Lists of numbers and code are still no words.
        for text in ["1,000", "a,b", "foo(x,y", "x=1,teh", ",teh"] { XCTAssertNil(CurrentWordExtractor.extract(from: text), text) }
    }

    func test_planForTheGrownWord_onlyWhileTheLettersLeadToThePickedWord() {
        let plan = { (text: String, typo: String, word: String) in
            TypoCorrectionReplacementPlanner.planForTheGrownWord(precedingText: text, expectedTypo: typo, correctedWord: word)
        }
        // #then the whole word is replaced when the letters typed since lead to the word picked
        XCTAssertEqual(plan("I will definate", "definat", "definitely"), TypoCorrectionReplacement(backspaceCount: 8, replacementText: "definitely"))
        XCTAssertEqual(plan("did you recieve", "recie", "receive"), TypoCorrectionReplacement(backspaceCount: 7, replacementText: "receive"))
        // and not when they lead somewhere else, or the word did not grow
        XCTAssertNil(plan("in wichita", "wich", "which"))
        XCTAssertNil(plan("I think wich", "wich", "which"))
        XCTAssertNil(plan("I think with", "wich", "which"))
    }
}
