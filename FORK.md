# Dyslexia-assist fork

Spelling help that keeps up with fast, error-heavy typing. Everything below runs on your Mac.

## Install

No Xcode needed. macOS 14 or later. Tested on an Apple Silicon Mac running macOS 26 only; the app also contains an Intel build that has not been run.

1. Download `Cotabby-Dev-<version>.dmg` from the [releases page](https://github.com/AmirFone/cotabby/releases), open it, and drag **Cotabby Dev** into Applications.
2. Open it. This build is not signed with an Apple Developer ID, so the first time macOS refuses: go to System Settings → Privacy & Security, scroll to "Cotabby Dev was blocked", and press **Open Anyway**. This is asked once.
3. Follow the app's setup: it asks for Accessibility and Input Monitoring (needed to see and fix what you type) and, optionally, Screen Recording.
4. Turn off macOS's own autocorrect (the Writing pane in Cotabby's settings has a button). Two autocorrects fight over the same word.

The app is named "Cotabby Dev" and keeps its own settings and permissions, so it can sit next to the official Cotabby. It does not update itself: a new version is a new download, and permissions carry over. The download is about 700 MB because the sentence model is inside it.

## Recommended setup

What gives the best results, in order of how much it matters:

1. **Run only one Cotabby.** The released Cotabby app and this fork are two typing assistants; with both running, the released one's ghost text also takes Tab and types words of its own. Quit it and take it out of System Settings → General → Login Items while you use this one. If it is running anyway, this build says so once at the caret when you start typing.
2. **Install the Gemma model for the word strip.** Settings → Engine & Model → download **tabby-2-base** (Gemma 4 E2B, 3.8 GB). The strip is ordered by a language model that reads back what you have written, and it uses the best one installed, with no setting to change:

   | Model (name in the app) | Size | First suggestion right while typing a word | After 2 letters | After 3 letters | Right verb form first | One pass | Used when |
   |---|---|---|---|---|---|---|---|
   | Gemma 4 E2B (tabby-2-base) | 3.8 GB | 83% | 83% | 90% | 94% | 11 ms | installed, and the Mac has 16 GB of memory or more |
   | Qwen 3.5 2B base (tabby-2-mini) | 1.3 GB | 79% | 79% | 86% | 90% | 8 ms | installed, 12 GB of memory or more |
   | Qwen 3.5 0.8B base (tabby-2-nano) | 0.6 GB | 76% | 76% | 84% | 89% | 6 ms | installed |
   | the built-in sentence model | already loaded | 69% | 67% | 79% | 84% | 5 ms | nothing else is installed |
   | no language model (word table only) | | 44% | 40% | 52% | 53% | | |

   Measured on the held-back long test documents (`Tools/prediction/README.md`); "while typing a word" is every moment with at least one letter typed. Before any letter is typed the first suggestion is right about 38% of the time with Gemma, and no model does much better there (a 12B model reached 39% where Gemma reached 36%), which is why the number over all moments is 72%. The larger Gemma (tabby-2-pro, 5.3 GB) is within half a point of tabby-2-base and takes half again as long per word.
3. **Settings → Writing:** keep **Show Next-Word Predictions**, **Hide Suggestions on Typo**, **Offer Corrections on Typo** and **Automatically Fix Confident Typos** on (the defaults), and press the button under **macOS Autocorrect Is Also On** so macOS's own autocorrect is off.
4. **Optional:** **Save Training Examples** (Settings → Writing → Training Data) if you want to train a model on your own writing later or see where Cotabby got a word wrong. It is off unless you turn it on, and it records what was shown and decided for each word, not only the result (see "Training data").

On a Mac with less than 16 GB of memory, install tabby-2-mini (or tabby-2-nano under 12 GB) instead of tabby-2-base. With neither, everything still works; the strip is just right less often.

**Turning it off and on:** Control+Option+C (⌃⌥C), from any app. Text written while it was off is left as written when it comes back on; help starts again with your next key. A short notice at the caret says which way it went, and anything Cotabby had on screen goes away. Change or clear the shortcut in Settings → Shortcuts → Toggle Cotabby.

## How it works while you type

- **Certain fixes happen by themselves** when you finish a word: `teh` → the, `becuase` → because, `enuf` → enough, `dont` → don't, typos before a comma or period too. A short green flash shows what changed; Cmd+Z undoes it.
  Two small trained models decide which fixes are certain (see "Auto-fix model" and "Two judges" below), and the spelling work starts the moment you press Space, so the fix lands before your next key.
- **Two words run together are split:** `nextdoor` → next door, `infact` → in fact, when the two halves are common words that really follow each other.
- **Shift slips are undone instantly:** `THe` → The, `kKing` → King (not `IDs`, `MHz`, or `iPhone`).
- **Names you spelled right are capitalized, not "corrected":** `walmart` → Walmart, `monday` → Monday. When a common word is one slip away (`hungary`: Hungary or hungry?) you get the bar instead.
- **Unsure words open a three-slot bar** above the word, like the iPhone: `"what you typed"` | **best fix** | runner-up. Tab takes the highlighted slot, ←/→ move, ⌥1/2/3 pick directly, or click. Return only picks after you move the highlight. Picking the quoted slot keeps your word and stops flagging it. Esc leaves this one word alone (no bar, no fix) until you move on. Shift- and Option-arrows go to the app. If you keep typing, the bar just goes away.
- **Next-word strip** above the caret while you type: up to five likely words, likeliest first, ordered by a language model that reads your last few sentences. That is what makes the verb form follow the tense you are writing in: after `Yesterday we` the letters `walk` offer **walked** first, after `She is still` **walking**, after `Every morning she` **walks**. It never offers slurs or swear words. Tab types the highlighted one (the first, to begin with) and the strip moves on to the word after it. → steps the highlight to the next word and ← steps back, then Tab or Return types it; ⌥1…5 pick a slot directly. The first arrow is only taken when the app has little use for it: → when nothing follows the caret on its line. Once → has moved the highlight, ← and ↑ step back and → and ↓ step on. With a line below, → past the last word moves the caret on to that line. With text to the right of the caret, and for ←, ↑ and ↓ before a →, arrows stay caret movement and the strip steps aside. Esc hides it until the next word.
- **Size and glass of the panels are yours to pick** (Settings → Writing → Suggestion Size, Glass). Size: Compact (the default, about a fifth smaller than before), Regular, Large. Glass: Clear (the default: smoked glass, the document shows through and the words are drawn bolder with a fine outline), Standard (the frosted look every earlier build had), Solid (hides the document, for the strongest contrast). `defaults write com.jacobfu.tabby.dev cotabbyPanelSize regular` and `cotabbyPanelGlass standard` bring back the old look.
- **The strip follows your keys, not the app.** It is redrawn the moment a key is pressed, for the text that key leaves, also after a hyphen or a slash and in apps that are slow to report what was typed (chat and browser windows take 30 to 400 ms). It stays when a message box grows a line, and a Tab pressed before the app has caught up is typed from your keys at once (0.4.22; before that it waited for the app, and the wait ended without a word if you typed on).
- **A Tab the strip takes types its word (0.4.22).** The key that picks is taken from the app before Cotabby knows the pick can be typed, so every pick that then gave up was a Tab that did nothing: "the word was highlighted, I pressed Tab, nothing came". Six ways that happened were found by reading the pick path and two recorded weeks, and each now has an answer. (1) The app had not reported your last letters yet: the pick waited up to 1.2 s and was dropped by your next key; it is now typed from the keys themselves, as fixes already were. Its Backspaces and letters queue behind your own keys, so they land in order whatever the app has reported. (2) An editable web page reports the space at the end of a line as a non-breaking space until the next letter comes (measured: `teh` and Space reads back as `teh` plus U+00A0), so after Space the field never "held the text the keys left" and the pick was refused; every kind of space is now read as the plain one (`InvisibleTextBreaks`). This is also the likely reason the strip for the next word so rarely stood ready in Teams after a pick (before the first letter in 12% of such words, against 91% in a desktop chat app, the same in a second week). (3) One read that disagreed with the keys ended the pick, and an app that answers its text and its caret in separate requests gives such reads while a key lands; the field is now read once more 30 ms later. (4) A pick right after another edit of Cotabby's own was refused while that edit's keys were landing; it is tried once more when they have. (5) Shift+Tab went to the app while the ring stayed up. (6) Whatever is left hides the strip, so a ring never promises a word a Tab did not type, and the reason is written to the training record (`pickMiss`).
- **Every word Cotabby types is checked, and a doubled first letter is put right (0.4.22).** The 0.4.8 check for a pick that lost a Backspace looked at the first read of the field with no key pressed since, and someone who picks a word types the next one at once, so most picks were never looked at; fixes were not checked at all. Two later weeks showed it after automatic fixes: for 8 of 4,420 the next word recorded was the first letter of the misspelling followed by the whole fix (`tthe`, `tThey`), always exactly one letter. On the later week that was 4 of 246 fixes in a browser and in Teams and none of 895 in the desktop chat app, after a pause and not during fast typing. The apps it happens in have their own autocorrect, and there the first Backspace after the app changed a word takes the app's change back instead of deleting a character. That cannot be seen from outside, the result can: the field ends in the first characters of what was to be deleted followed by the whole word that was typed, which no edit that landed and no in-between state of one reads like. Now every pick and every fix is checked on the reads that follow, the letters you typed since are allowed for (they are known from the keys), and a leftover is deleted and the word and those letters typed again, once (`PickLeftover.landing`, `WordPredictionController.checksLastEdit`). The check runs before the spelling stages see the read, so the leftover is not judged as a word you typed. Two autocorrects on one word is what this repairs after the fact; from 0.4.23 the fix is typed before the app's autocorrect can act (see below), so Teams' "Correct words while typing" no longer needs to be switched off.
- **A short slip you always fix the same way is fixed for you (0.4.22).** On a recorded day one four-letter slip was decided 155 times; the writer ended on the same word every one of the 90 times the outcome is known, and still got the bar for 81 of them, in runs of up to 35 in a row. The counts behind the habit rule never forget: one undo had halved the count of the right fix, wrong automatic fixes typed past weeks earlier had run up the count of the slip's other reading, and "a habit must outnumber its rival four to one" then needed dozens of picks to be true again. So the last three outcomes of a slip are now remembered in order, and when all three made the same fix, that fix is made at the space (`PersonalCorrectionMemory.settledFix`; slips of up to five letters, where it was measured). An undone fix is an outcome too: one undo takes the slip back to asking until you have chosen the same word three times running. Replayed over the two weeks this would have made 229 fixes that were only offered; of the 104 whose outcome is known, 98 were the word the writer ended on. A longer memory that allows one exception made more fixes with as many wrong, two outcomes made more wrong ones, and lowering the model's confidence bar was no alternative (between 0.7 and 0.8 it is right about half the time).
- **From a recorded day on 0.4.41 (0.4.42).** Speed held: half the strips within 3 ms of their key, nine in ten within 38, and none of the 121 slips fixed unasked was undone. What was left, each with a test that failed first:
  - *Slips the sentence settles are fixed.* The trained judge knows spelling and word pairs and little about the sentence, so a slip with one obvious reading (`for that tvble`) stood on the bar with the right word first. The strip's language model has by then worked out how likely every word is at that place; at the Space that ready answer is read for each candidate, with no run of the model (`AutoFixInContext`, `WordLanguageModelService.likelihoodsInHand`). A first candidate the judge gives at least 30%, for four letters or more, is fixed when it holds 98.5% of the candidates' share. On 16 recorded days, 148 of 2,312 offers become fixes, 58 of the 60 with a known outcome right (the judge alone: 976 in 1,000), some 8 in a day of 1,500 words. It never reorders the bar, and leaves names and short forms alone. "The strip leads with the same word" was tried first: right nine times in ten, not enough. Letting the model veto fixes was tried too: 11 of 12 vetoes took back a right one. The record keeps the share as `fit`.
  - *Space and Tab in one motion on a slip.* The strip for `lonf` stood on `longer`; Space and Tab came before the next strip was drawn, the Tab was taken and nothing was typed (twice in one message). It now types the ringed word over the slip and its space. A finished word that is a word is left as before.
  - *`wont` is `won't`.* It was missing from the contractions, so it was never fixed, and the strip offered it with the Tab key on it.
  - *Replies to a long message in Teams.* First put down to the app being slow, and wrong. In four messages of two recorded days no read of the box matched the keys from the first letter to the last: every fix and pick (19 of 19) was seen in the field only after another key, where in all other messages 176 of 182 were seen at once. Each quoted a long message. The app cuts such a quote to two lines, the mark drawn at the cut (`…`) stands in the text it tells, and the caret's count passes over it, so every read ended one letter early; in a cleared reply the first letter was glued to the quote's last word. `CaretAmongBlocks` now passes over that mark as the caret does. Three dots someone typed in a quote are counted, and are told apart by where the caret then lands. The version of Teams at hand did not tell the mark, which is why typing replies to long messages in it had shown nothing.
  - *A caret told short for any other reason.* This was the third character found missing from Teams' count. `CaretShortfall` learns the next one from the text itself: when it grows behind the caret key after key, always the same few characters behind, the caret is that many further on. Only in Teams, gone with the first read that tells the caret at the end or with another message.
  - All test documents are now also typed as a reply to a cut quote, and one test holds every read of such a reply against the text typed: it fails for every word without the fix. Outside those four messages Teams did as well as the other chat app of those days (strips 4 ms after their key against 3, as many slips fixed).
- **A field that changes its frame is the same field (0.4.42).** Onesheet, a notes app, is one web text area that grows with every row and moves for half a second when a section opens. Each new frame counted as another field, and the spelling check waiting for the word just typed was dropped. The same element is now the same field as long as its frame overlaps where it was; another element in the same place still is too, since some apps hand out a new one for a field that stays (`FocusedInputPollingSignature`, `FocusedInputPollingSignatureTests`).
- **Three waits found in the profile of the same two days (0.4.42).** 2,784 words: half the strips came within 3 ms of their key, nine in ten within 36, and 2% had anything of a tenth of a second. The model had the next answer ready for 81 words in 100, and most of the rest fell in groups. Each has a test that failed first (`WordLanguageModelReadinessTests`).
  - *The first word of a message.* A sent message joins what the model reads a quarter of a second after Return, when the empty box has been read already, so the first letter of the next one paid for reading it: 70 to 200 ms. The box is now made ready again when that happens (`RecentWriting.onAdded`, `WordLanguageModelService.getReadyAgain`). A box an app shows empty right after Return was not told as a place the caret rests, so it would have been the sent message that was made ready; it is told now (`noteFieldHasNoText`). In a conversation of six messages on the real model, the first strip was late six times before and not once after.
  - *A pick of the second word or a later one.* Only the strip's first word is read ahead, and after another the next strip was late 63 times in 68. The text is now read ahead when the arrow puts the ring on the word (`onPickForeseen`).
  - *Short forms.* `qa` or `hr` is in no list and begins words that are, so it was not read ahead as it stood: late 86 times in 94. One the writer has used before now is (`noteFinished`); replayed, 57 in 100 are ready, for some five more texts in a hundred words.
- **Four faults found by typing in the real chat app (0.4.42).** Each has a test that failed first.
  - *Typing in the middle of a line.* The pieces of text on screen are kept for a moment while the text is read at every key. A piece edited in its middle was not found in the text again and was skipped, so for that read the caret stood at the end of the line above: the strip jumped there and back, at nearly every key. The caret's line is now recognised by what stands before and behind the edit (`AXTextGeometryResolver.editedRun`).
  - *A slip under a code block stayed.* From that wrong place the app said "code", and the fix was offered and not made. Code at the caret's place now counts only if some code holds the word (`DrawnCodeAtCaret`).
  - *A smiley gave the next word a capital.* It is told as a joiner and two line breaks, the same as a new line typed behind a smiley. What follows tells them apart (`InvisibleTextBreaks.withSmileysInTheirLine`).
  - *`raphael`, `ives` and `ellington` in the strip.* These are the few words the model cuts into a bare space and the rest, and they were given the whole likelihood of a bare space, which is high in front of a smiley or a sign. `raphael` was in 47 strips of the two recorded days. They now get as much of it as they are common among all words (`LanguageModelLexicon`).
- **The strip after a message start, a mark or a name (0.4.41).** Every late strip of the same two days (477 of 4,533 words, over 50 ms) was given its cause. 327 of them had their answer worked out only after the Space, and three kinds of place stood out that 0.4.40 still left out. A word with nothing before it in its sentence was late in 160 of 458 cases: an empty box is always the same question, so its answer is now kept for good (`emptyText`), and behind a full stop, a comma or another mark the answer for the text after its Space is worked out at the mark. The word after one that never stood on the strip was late in 109 of 352; 100 of 121 such words were kept as typed, names and work terms, which were not read ahead because no list has them. They are now, once nothing in the list begins with them or the writer has used them before (`isWritersOwnWord`). Short messages with names and marks, typed at 150 ms a key with the real model in an optimized build: next strip ready for 42 of 79 words in 0.4.39, 46 in 0.4.40, 78 now; a long text 75, 83 and 89 of 89. It holds at 70 ms a key, and at 50 ms (some 240 words a minute) 163 of 168 are ready. The number of model runs is the same. The model is also woken with the Mac, its screen or an unlock (`wakeWithTheMac`): a writer who comes back to a caret that never moved clicks nowhere first, and the clock that measures the rest stands still while the Mac sleeps. On the development Mac the first run after a rest of 3 to 15 minutes went from 104 ms to 37 ms with 0.4.40.
- **What two recorded days showed (0.4.40).** The first profile from the writer's own Mac (an M5 with 32 GB, 25,920 model runs, 4,533 words), read with `read_profile.py`. Each point below has a test that failed first or a measurement before and after.
  - *Replies with a quote in Teams.* With a quoted message in the box, Teams tells its text with line breaks between the blocks and its caret without them, so the caret was read four letters too far left. Every fix and pick is checked against the text before the caret, and none of it ever matched: no strip, slips left as typed, Tab gone to the next button. Teams can be asked for the text a second time without those breaks, and the caret is now carried from the one to the other (`CaretAmongBlocks`; three requests, about 0.4 ms, and only while a caret is told short of the end). A cleared reply is an empty line and no longer "behind the quote's last word". The simulated app can now quote a message, and all test documents are typed as a reply: 18 failures without this, none with it.
  - *The next message after sending one.* Teams takes about a fifth of a second to empty its box, and what is typed in that moment goes with the sent message. The keys then held letters the field never would, no read matched, and for as long as the writer typed on, the new message had no strip and no fixes. A read that is the typed text without its first letters now says which ones were lost (`TextFromKeys.loseTheStart`).
  - *Where the strip stands in a message that wrapped.* Teams tells the frame of the whole text and nothing about its lines or letters. The strip went by the message box, so it jumped by up to 40 points between two reads, and in a reply the quote was counted in. The text is now laid out in its own frame: the height gives the lines, the widest line the size of the letters (`WrappedTextCaret`). In a reply of three lines, 330 of 330 reads had a real place, where two in three had been guesses.
  - *Paragraphs in Teams.* It reports one line break for a blank line, so everything typed under one contradicted the keys. The first letter read under such a line now says so, for that box only (`TextFromKeys.followTheApp`): counting two breaks as one everywhere cost fixes in apps that are late but exact.
  - *Teams' own autocorrect.* It can change a word a moment after the writer has gone on to the next ones. The text was then given up, nothing looked again, and Tab typed nothing. A read that differs from the keys in one earlier word is now the text.
  - *Code in a message.* The first word of a code block could get a capital (`def` became `Def`): whether text is drawn as code was asked of a point on the screen, and a full box scrolls when a block opens in it. When the text found there does not hold the word, the box's text that does is asked instead (`DrawnCodeAtCaret`). A word behind inline code began a sentence, because the seven invisible characters the editor puts there were read as line breaks.
  - *One odd read.* After a fix Teams draws the line again and can answer once with letters missing. That one read made the text unknown, and the next Tab did nothing. The reads after it now say which of the two was wrong (`takeBackTheDoubt`). A comma right after a pick goes against the word also when the caret is told from before the pick's space.
  - *A chat app that stops reporting its text.* One word in eight typed in Teams had no usable read of the field, in stretches of up to fifteen words and twenty seconds. The causes above explain part of it; the rest is the app answering at once with the same old text. 32 of the two days' 37 unconfirmed edits and 3 of 4 picks that typed nothing for want of the app were in Teams. After 1.2 s the old text was believed, so the strip went back to a word written long ago and Tab was counted on it. An old state several changes back is now waited out for up to 5 s after the last key (`isFrozen`), also after a click or a Return; Tab types from the keys; the strip moves along at the width of a letter while the app is silent (`FrozenCaret`); and a fix is confirmed by the first read that shows it, whatever was typed since. The simulated app can now freeze, and the document and random-writing tests run in it.
  - *The model kept ready between messages.* llama.cpp lets go of a model's memory three minutes after its last run. Runs after a longer rest took 250 ms to 1.2 s, against 40 to 55 ms after a shorter one. It is now kept for fifteen minutes (`GPUMemoryRest`), a click or a new field wakes a model that has rested (`wake`), and the text of a field is read when the caret comes to rest there, not at the first letter (`getReady`).
  - *The next strip ready at the Space.* 39 words in 100 were not, half of them because the word had just been fixed and the answer had been worked out for the slip. The answers are now worked out for the word as its Space will leave it and for the first word on the strip. Estimated on those two days: 62 in 100 ready before, about 81 after.
  - *Half the model runs.* Finishing a word used to run the model again for an answer it had (3,636 times); its memory now moves on with no run. The exact pass and the look-ahead go through together. The same text typed at 150 ms a key: 437 runs before, 226 after, and a third less time on the GPU.
  - *Fixes worked out before the Space.* Letters that can no longer become a word have their fix ranked in the pause after them (`getReadyForTheSpace`), so the decision at the Space takes about 1.3 ms instead of 5.5 on an M3 Max; the Space decides as before, from work already done.
  - *Damage in a very late app.* Typing at random found an old bug: with the text unknown (Delete, Return, a word, an arrow), old reads that grew by a letter that had also been typed since were taken for the app catching up, and a capital went into the middle of a word (`before` became `befoFor`). In an app 400 ms late with a key every 18 ms it hit 11 to 19 of 190 sessions, before these changes as after them; now 0 of 100.
  - *Old reads after an arrow, once more.* The same random typing, 400 ms behind: Right through existing text makes the text before the caret grow, and two such reads were taken for the app catching up with typing (`recieve` became `runtil`). Typing never shortens the text behind the caret and moving does, which tells them apart. With the text lost twice in a row, one letter or a lone space in common is no longer proof. The seed that failed 21 times in 100 now does not, and 300 new sessions ran clean.
  - *Logs in the download.* Two of the build tools' own log files had been picked up from the resources folder since 0.4.12 and shipped inside the app. Folders named `logs` are now left out of the project.
  - *Found and left alone.* 95% of Cotabby's processor time is on the slow cores. macOS puts short bursts of a background app there, and none of the public ways to ask for a fast core moved them.
  - *The record.* The strip after a pick from the spelling bar is timed from the pick (19 of the 32 "latest strips" were the writer choosing). A word typed while the app was frozen says for how long.
- **A profiler that says why a moment was slow (0.4.39).** "It feels slow" could be a model that had gone cold, a GPU another app was using, a Mac out of memory, two of Cotabby's own models at once, or work nobody waited for, and the record had one number per word for all of these. Now every run of an on-device model, every word finished with the strip on and everything that went wrong is written down with where its time went, and beside it what the Mac was doing and which apps were using it most. It goes out with Export, and `Tools/training/read_profile.py` reads it. Always on, because it holds no text; see "The performance profile" below.
- **Snappier typing (0.4.38).** Sixteen readers looked for work done on every key; each claim was then measured before and after in its own copy of the code, and only changes at least 20% faster with the same output were kept, none touching a wait. Kept: the bar's fixes for an unfinished word are ranked when the writer pauses, not at every key, since the bar waits for a pause anyway (a mid-word slip key went from 24 ms to about 2 ms in a debug build); one dictionary scan serves the strip's forgiving list, its near misses and the spelling bar for the same letters; the language model keeps its last three answers, refines its numbers in place, and searches its word list without copying; the front app's names are kept per process and the front app's ID from activation notices, not asked of macOS at each key; the strip's switch is read alone, not with every setting; the focused element is tried before its neighbours are read; the strip and bar panels are only told what changed; the field-edge icon is measured once; learned fixes, My Words and the correction journal are stored off the main thread; the sentence pass searches the field once per sentence and lowercases it only when something was turned down; the training record answers plain words without its address rules. Not kept: 23 other claims, measured no faster, not real, or changing what the writer sees, and one that was faster but moved a system spell check onto the Space key, where an automatic fix races the next word.
- **Words you begin wrongly come back in the strip (0.4.38).** The strip offers words that begin with the letters typed, and forgives a slip only among the commonest words. A word the writer uses all the time but begins wrongly (their own example: a word typed `con…` that begins `can…`) left the strip at the first wrong letter. On two weeks of their record, a word finished eight times or more was in the strip at 98% of the strips drawn while the letters began it right, and at 49% once a slip was in its start. The fixes on record now say what such letters meant: when slips that began with the letters typed were fixed into the same word at least twice (`PersonalCorrectionMemory.wordMeant(byStart:)`), that word goes in the strip (`NextWordPredictor.withWordMeantByTheseLetters`): first when nothing shown begins with the letters, else right behind the Tab word. Replayed in order over the two weeks, it showed the finished word at 452 strips where it was missing, 333 of them in the Tab slot, for 15 strips that lost the finished word from the Tab slot and 10 that pushed it out of the five. Tried and not shipped: matching the letters against any word the writer uses often, within a slip or two (the word put in was the word finished 12% of the time), and learning starts from every word's typing path (twice the noise for half again the gain).
- **Drop a screenshot on the note card (0.4.37).** Dragging a screenshot onto the card did nothing: no part of it took a drop. The whole card now does (`NoteCardDropView`, around the SwiftUI card), with a box in the Screenshot part that says so and lights up while a picture is over it. It takes a picture file (a screenshot dragged from its thumbnail or from Finder), picture data dragged out of an app, and a picture an app writes only once it is dropped. A drop that is not a picture is refused and the card says so. Paste and drop read the pasteboard one way (`NotePictureReader`), and both cut a picture's longest side to 2,400 pixels, since every note's picture goes into the export as base64.
- **From the feedback notes (0.4.36).** Two notes on 0.4.35 and two asks about the note card itself.
  - *Right steps along the strip while a word is typed mid-sentence.* Fixing a word in the middle of a line (cut with Option+Delete, begun again), the writer pressed Right to reach the word they wanted. The first Right was left to the app whenever text followed on the line, so the caret jumped into the next word, the strip went, and the Tab after it typed a tab into the sentence. Both notes were this. With letters typed before the caret, Right now steps along the strip, and the press past the last word is the caret's again (`isFinishingAWordInsideTheLine`).
  - *Pick all that fit.* The card's "What went wrong?" took one answer out of five. It now has ten (Tab or arrows didn't work, didn't learn my word, got in the way, showed in the wrong place and something else are new), as many as fit to a row, and any number can be picked. A note keeps every kind picked (`kinds`) and still writes the first as `kind` for older readers; notes written before read back with their one.
  - *The screenshot says where it stands.* The picture row showed only once a picture had been taken, so without Screen Recording the card never mentioned pictures and no note had one. The card now always has a Screenshot part: the picture with its tick box, a line saying Cotabby could not take one, or a line asking for Screen Recording with a button that asks macOS (or opens the pane in System Settings when macOS has asked before). Paste Screenshot puts a picture from the clipboard on the note instead, so a screenshot taken with Control+Shift+Command+4 can go with it whatever the permission.
- **Large pastes (0.4.36).** Typed under and inside 56,000 to 60,000 characters of pasted prose, code and one-line JSON, in a plain and a slow app: slips were fixed and the paste was left as it was. Tests only; the real Teams box is still to do.
- **From the feedback notes (0.4.35).** Five notes written on 0.4.33 and 0.4.34, each traced in the record and fixed with a failing test first.
  - *Tab after a space in a chat app.* Some chat and desktop apps leave the space after a word out of the text they report for seconds; in the record, 80 checks of a fix in one app waited for the field, half of them for 3 s or more, and most of those fixes did land. After 1.2 s such a read was believed, so the strip offered the ending of the word just finished, or Tab found the field "behind" and typed nothing (`hostNeverCaughtUp`). A read that lacks only the space at the end is now always the app being late, however long it takes.
  - *A word you fixed once can still become yours.* A word picked away from once (a product name you let the bar change one day) was never kept as typed again, however many sentences you left it in afterwards. It is now kept after six lines, and three more lines for each fix on record, so a slip you do fix stays a slip.
  - *Help in the feedback note itself.* Cotabby stood down while the note's card had the keyboard, so the note got no strip and no fixes. It now helps there like anywhere else, and keeps nothing typed in the card in the training record.
  - *A picture with the note.* With Screen Recording allowed, the card takes a picture of the window you were typing in as it opens, shows it, and saves it with the note unless you untick it. Pictures stay on this Mac in `note-pictures` beside the record and are deleted with their note or the record. An export writes each picture into its note as base64 (`picturePNG`), so the export is one file to hand over.
- **Found typing in the real chat apps (0.4.35).** Each with a failing test first.
  - *Fast typing after a fix could go round in circles.* A key typed while a fix was going out is held and typed again after it. When the held key had been posted by another program (a tool driving the keyboard, a remote keyboard), it lost Cotabby's mark when posted again, was taken for a new key and held once more: the same keys went round for twenty seconds and never landed. A held key now goes out as a new event Cotabby makes, with the same key, modifiers and text, which keeps its mark.
  - *The letter after a fixed word could land in front of the fix.* Typed fast in a slow app, `configuraton f` became `cconfiguration ` with the `f` gone. The fix could not go in place of the Space, so the Space reached the app and the `f` behind it was let go at once, in the same instant as the fix from the read; the `f` reached the app before the fix's Backspaces. A key held behind a fix now also waits while the read will still type that fix. The debug log now names what kept a fix from going in place of the Space.
  - *Tab in the note's own box.* Tab typed the ringed word everywhere except the feedback note, which reports itself as a one-line box, where Tab is left to the app. In Cotabby's own boxes Tab is the strip's.
  - *A word you type every day leads the bar.* `cononcial` was offered as `council` before `canonical`: the slip swaps `ic` into `ci`, which sounds like `council`, and nothing on the bar knew the writer types `canonical` far more often. A word typed at least 20 times, ten times as often as the bar's first word, and spelled closer to the slip, now leads; the bar is shown and nothing is fixed unasked. Replayed over the writer's week: right word made or shown first 81.8% to 82.0%, nothing else moved. Without "spelled closer" it went down to 78.3%: everyday words are near many slips.
  - *Code a chat app drew from typed backticks.* Teams turns three backticks into a code block and a pair into an inline code span, and takes the backticks out of the text it reports. A slip there was fixed like prose (`retrun` became `return`, a line's first `if` got a capital). Before a word is changed unasked, the app is now asked whether it draws the text at the caret as code; if so the word is only offered on the bar. The question costs under a millisecond and is asked only of web-drawn chat boxes, only when a fix is about to go out.
  - *The first message after the box was emptied.* After a fix, selecting everything and deleting it left the fix's check open for three seconds, and while it was open the keys were not followed: the next message had no strip and its slips were fixed late or not at all. A check the keys can no longer tell ends at the next read. A `> ` quote or a code block, whose marks the app takes out of the text, no longer keeps the keys from learning the text either: two reads that grow by the keys typed between them are enough.
  - *A finished reset kept the fast fixes off.* When the box is emptied, the text model's memory is reset, and a fix typed from the keys waits while a reset is due. The reset was only marked done by a suggestion request waiting on it, and a writer typing faster than a request can start never left time for one, so a whole burst of slips was left as typed. A reset now marks itself done.
  - *Fast typing right after the box was emptied.* Each read that showed every key was left for a pass over the field that a fast writer never leaves time for, so the first line could go by with the text unknown and a slip in it unfixed. Two reads that grow by the keys now tell the text even when the newer one shows all of them; a read that fits more than one place still tells nothing.
  - *Tested in the real Teams box, in a chat with yourself:* plain and multi-line replies, pasted code then prose, a ``` block, inline code, a long pasted page then typing, a thread, quotes and lists, the caret moved mid-sentence, Tab picks (also right after a space), Cmd+Z after a fix, an @-mention, a `:` emoji name, and editing a sent message with the Up arrow. Left as they are: Teams' Cmd+Z takes back the slip together with its fix; Cotabby's emoji picker opens on `:` and closes itself about 0.2 s later when Teams' own picker takes focus.
- **The pause card keeps out of the way (0.4.34).** A hunt through 0.4.33 for glitches found about thirty, each shown by a failing test before it was fixed. The worst were in the new card. It types again everything from the slip to the caret, so a mention or a pasted link in between came back as plain text: it now only goes over text you typed (an `@`, a paste, a cut or an undo makes it forget the slips before it, and so does a chip the app reports as one). Left and Right are yours and close it. Escape and Option+number in its first 0.35 s were meant for the strip and do nothing. It also comes after a word picked with Tab, waits from a key the spelling bar took, does not bring back a word you waved away, and goes on helping with a slip you always fix on it. With nothing to ask about, a pause reads nothing.
- **Undoing teaches (0.4.34).** A fix from the list of certain misspellings (`dont`) was made again in every sentence however often it was undone, and so was a capital added to a lowercase word. One undo now leaves the word alone where it stands, a second one everywhere. Three automatic fixes in a row that you changed into another word end a habit, as three undos do. `(i)`, `i)` and `i.` at the start of a line stay lowercase.
- **The strip (0.4.34).** When a late answer from the language model changes the order of the words, a Tab or Option+number within 0.3 s types the word that stood there before, the one you were going for. Escape on one word no longer silences the next one after the arrow keys or Home. A letter typed right after Tab is not swallowed by the pick. Clicking a word works with the caret in front of other text. A word typed once in capitals, or in capitals in a paste (`SELECT`), is offered in lowercase; two words joined by a dash are not learned as one. Five words at most: a recent word could make a sixth, with a key that did nothing.
- **Smaller (0.4.34).** Shift+Return on the spelling bar is the app's. The bar closes once you have typed further than a pick can reach back (12 characters); left up by a busy Mac, it took Tab and did nothing. A pick before a hyphen or slash types no space. The feedback note left open behind a click no longer switches Cotabby off, and it says so when it could not be saved. Holding the on/off shortcut flips it once; one set for the first time works without a restart. A finished sentence is learned from in a gap in the typing and not while you type. A language model that failed to load is tried again after 30 s. Words you chose "Don't Suggest" for are listed in Settings → Writing, with a button to allow them again. More file endings are known (`main.cpp`, `photo.heic`).
- *Left alone on purpose (0.4.34):* a chat or document field with "password" or "secure" in its label still gets no help, because a real secret may be typed there. A word with its first letter wrong or missing (`sertain`, `nowledge`) still gets no strip, only the bar after the space: looking further made the first suggestion worse for every other word.
- **An offer you typed past comes back when you pause (0.4.33).** The bar for a finished word goes away with the next word's first letter, because the strip needs its place. In the middle of a thought that is a tenth of a second or three, so whether help came depended on how fast you were typing. In the writer's own record about four hundred finished words were offered a fix and left as typed, more than half with the bar up for under 0.4 s. When you stop for a second after a word, the slips still within reach (about 118 characters back, same line) now come back once, together, on the review card: Tab or Option+number fixes, Escape keeps, typing on closes it. A Tab in the first 0.35 s was meant for the strip that stood there and does nothing. The same place is never asked about twice, a word typed past on the card twice is left alone, and names and acronyms are not asked about. It follows the spelling offers' switch. `PassedOffers`.
- **Give Feedback (0.4.33).** When something goes wrong, double-click in the text (or press Control+Option+F, or use the menu bar or the strip's right-click menu) and a small note opens: what happened, in one click and as many words as you like. It is saved on this Mac with the text around the caret, the app, why nothing was shown and how slow the last half minute was, and goes out with the training data export as `"scope": "problem"`. Saved even when recording is off, since you wrote it yourself; listed under Settings → Training Data, where each can be deleted. Never in a password field.
- **Below a long paste (0.4.33).** Typing under a page of JSON, code or a log: the text kept before the caret now begins at whole steps, so the language model no longer reads it all again at every letter (minified JSON: 18.9 s of model time down to 1.5 s for the same typing). The strip is drawn at the line being written and not up in the paste, also when the sentence repeats a short line of it. Prose below a closed code block is prose again, whether or not the block's beginning was read: each read now says if it is cut (`textBeginsMidField`) instead of leaving it to be guessed from its length.
- **Smaller (0.4.33).** Three names of tools in five words no longer silence the strip in a sentence that is otherwise English. A first word waved away with Escape is offered again in the next message, also in a slow app. An Electron app that refuses the request to open its text to other apps is asked again each time you come back to it. Two elements of an app that share a hash are no longer taken for one. A fix taken back at the place where the kept text moves on is not made again.
- **The spelling bar's keys are its own (0.4.32).** Tab, Return (after an arrow) and Option+digit on the spelling bar typed the word *and* went on to the app, in every release from 0.4.23 to 0.4.31. In a chat box that Return sent the message, with the slip still in it; that Tab moved to the next control. The bar forgot it had taken the key in the same step in which it closed. The text came out right with Tab and a digit, because the pick deletes back to the word and took the stray tab with it, so neither the unit tests nor the on-screen suite saw it. The test window now writes down every picking key it is given, and the suite checks that list (`E2E_ONLY=barkeys`; it fails on 0.4.31).
- **Tab on the bar when the next word is already begun (0.4.32).** The bar stays up for a moment while the writer types on. A Tab in that moment was taken and typed nothing. It now fixes the word the bar shows and keeps what was typed behind it (`wich ho` → `which ho`), or replaces the word as it has grown since (`definat` offered, `definate` typed).
- **A random writer (0.4.32).** `RandomWritingTests` types at random through the same rig as the whole documents: slips, picks, stray Tabs, clicks, arrows, deletes, undo, paste, sent messages, boxes that are redrawn, emoji, Arabic and Hebrew, and 300 equal letters, into apps that are prompt, late, uneven or that freeze. It knows no expected text; it knows what must never happen (a right word changed, an edit that touches more than its word, a key taken for nothing, no strip or no fix afterwards). A few sessions run with the suite; `TEST_RUNNER_COTABBY_SESSIONS` and `TEST_RUNNER_COTABBY_SEED` run thousands, and a failure prints its seed. It found these, each with a test of its own: after an arrow, a click, or a box redrawn in a late app, a read from before it was believed, and the next fix deleted too few or too many letters (`tommtomorrow`, `aaddress`); two Deletes right after Return brought the old line back; a mark typed right after a pick lost the letter typed behind it; a fix could be placed right after a click on the line from before it; a sentence that began with `ﬁ` or `ß` got two capitals.
- **Two words run together are not turned into one other word (0.4.32).** `contactus` became `contacts` and `canagain` became `canadian`, unasked: the judge was trained on single words, and the two words were only a weak rival. When the letters divide into two words that are known to follow each other, the bar now asks. Over 6,000 run-together pairs, changes to another word fell from 81 to 18 (all 18 only a capital on a word the dictionary has, `Todo`), with as many right fixes as before; the replay of a recorded week is the same to the last number. After a comma with its space missed (`was,from`) the word behind the comma is read by itself; the bar used to offer one word for both (`waveform`).
- **A slip in a name ends as the name (0.4.32).** `tuesday` typed right has always become Tuesday, but `tuseday` became `tuesday`, and so did every misspelled country, month and first name, fixed unasked or picked from the bar. The word list behind the fixes is all lowercase. A fix now gets the same look at the system checker the typed word gets: `amercia` → America, `janury` → January. A name that is also a word (`march`, `bill`) stays as it is. The replay of a recorded week is the same to the last number; the slowest hundredth of keystrokes takes about 1.5 ms longer.
- **Late apps, the last of it (0.4.32).** Found by the random writer, each with a test: a read of the line above is no longer taken for the line being typed (two lines typed quickly in an app 400 ms behind: `could` became `couOn`); the wait for a quiet field starts over when a key comes in the meantime (`undall`); a letter typed behind a word that ends in it (`right`, then `t`) is told from the read before it by the whole text, which an arrow leaves as it was; the old text of a word changed behind the next one is not taken for leftover letters and deleted twice; and a Space pressed within ten milliseconds of the comma after a pick no longer leaves `can ,and`.
- **What the keys know, played against every late app (0.4.32).** A pick and a fix are counted on `TextFromKeys`, the text as the writer's keys say it must be, so a wrong letter there is a doubled or a missing letter in the field. `TextFromKeysModelTests` plays a writer and an app that is behind by any number of keys, made up at random, and asks for one thing: when the keys say what the text is, it is. 10,000 stories run with the suite in a few seconds (`TEST_RUNNER_COTABBY_STORIES` for more; 450,000 were played for this release, 18 million steps). It found what months of examples had not: an app read twice in the same old state was taken to have caught up; Delete held down right after a click; a slip put right inside a burst, shown late; a letter deleted the moment an app redraws its box; a box redrawn in the middle of a pick; Return, Delete, Return; and a new line measured by texts from before Return. All fixed. Three cases that need an app many keys behind are left out on purpose and written down next to the step they belong to.
- **Capitals an app adds itself (0.4.32).** Where an app turns `to` into `To` as it is typed, its old text was taken for new text, and a second Tab typed letters behind the tab character the first one had left. Deletes and a Return pressed at once in a late app could put a capital in the middle of a word (`CoulWhich`). A fix for a word you have clicked away from is no longer typed while the app still shows the text from before the click.
- **Breaking the code to see which test notices (0.4.32).** `python3 Tools/mutants/run.py <source files>` makes a copy of the repository with every small break in it (a condition never taken, a line left out), switches them on one at a time and runs the tests that reach each. A break no test notices is a rule nobody checks. In `TextFromKeys` 42 were unnoticed; some were lines that did nothing and are gone, the others have a test now. It takes a few minutes for that file. Random sessions that ever failed are typed again on every run of the suite (`RandomWriting.seedsThatFailed`).
- *Left alone on purpose:* a slip ended with Return is still only offered on the bar. Of the sentences in the record whose last word is in no bundled list, more than half end in a word the writer uses all the time, and a fix made on Return goes out in a sent message before anyone has seen it.
- **A bug sweep after 0.4.30 (0.4.31).** Twenty readers each took one part of the strip, the spelling bar and the field reads and looked for what the last releases broke; a second reader tried to knock down each finding, and the recorded day was read for each one that stood. Fixed, each with tests that fail on 0.4.30: (1) *A word typed straight in front of another* (`my wo|name`, no space yet) got no strip and no spelling bar: the letters were taken for the front half of a word being edited. A word whose letters were all typed where the caret stands since it last moved is now a new word, so the strip and the bar both come, and a pick there ends in a space so the two words do not run together. A click into a word (`brox|wn`) is still left alone. A second Tab in front of the word types its word too. (2) *After a fix, catching up with the field could stall for seconds.* The check that a fix landed stayed open while every read showed the text just before it, and while it was open the strip did not follow the field; the record shows none of these before 0.4.28 and six to nine a day since. A check is now given up after three seconds whatever the reads show (`unverified`). (3) *A spelling-bar pick was never checked*, so one the app never applied left the strip working from text the field did not hold. It is now checked like any pick, and one that never landed (`notLanded`) puts the strip back on the field's text. (4) *A letter typed after Right or Left moved the highlight* froze the strip on the old words until the next word. (5) *Don't Suggest* on the strip's menu left the word on the strip, and the next Tab typed it; the strip is now drawn again at once. (6) *Long fields cost more on every key than they had to.* The text read from an app came back as a bridged string, and every count and comparison on it walked the whole field through Core Foundation: with a non-breaking space in it (the space web editors report while you type) that was 2.9 ms for an 8,192-character read on this Mac, about three times that on a slower one, paid several times per key. The two sides of the caret are now copied into native strings once per read (0.23 ms), and two log checks that counted the whole text now test something cheap first. Found and left alone, with the reason: an app's own autocorrect acting while the text is unknown, the first letters after a click, and a sentence start in Teams (each fix would loosen a guard against doubled letters, and the record cannot show any of them yet); a stray click on the strip, and a batch of fixes held past its time.
- **The sweep, second half (0.4.31).** Twelve readers then wrote 124 scenarios for the strip, the bar, the gate and the record, each run in its own copy of the code, and about 3,500 generated cases typed slips at every place in messy paragraphs (brackets, quotes, emoji, links, code, bullets, no-break spaces, Japanese), expecting exactly what plain text gives. Fixed: *Contractions* no longer get a bar one key before the apostrophe (`didn`, `couldn`), nor when the caret goes back in front of one. *A link, an address or `snake_case`* edited from the middle is left alone; a dotted name gets offers only. *Code between backticks* is offered fixes and never changed. *A slip right after an open quote* (`“recieve`) is offered its fix and never changed unasked: the quotation may be of the slip. *Long messages* were read from the start on every key: a slip finished at the end of one took 23 ms to judge and now takes 4; each key cost 1.8 ms and now costs 0.35; the capital after a full stop in a long document 4.9 ms and now 0.7. *Past about 8,000 characters* every read starts one character later, so the strip was drawn twice per key, waited for the language model at every letter, and no finished word or username was recorded; those comparisons are now made on the end of the text. *Sentence starts* on the strip follow the capitalizer: not after `"Why?" he`, `U.S.` or `J.`, yes after every kind of line break, and `1.` at a line's start gives a capital. Finished sentences are no longer cut at `e.g.` or `Dr.` before they are learned. *Keys around a pick:* a Space typed before a queued Tab pick ran is held and dropped if the pick types its own space (it used to leave the word untyped); a letter typed there makes the pick type nothing instead of a word the writer never ringed; Shift+Space and Option+Space count as a space after a pick; a letter the app showed before its key was heard is not doubled; Home, End, Page Up and Page Down take the strip down; Option+Delete forgets the word it deleted. *The bar:* Up at its first slot stays there, and a bar pick adds its space only when a word follows.
- **Whole documents, typed from the first key to the last (0.4.31).** Until now the spelling side, its bar and the strip were each tested with the other two faked, on one word in ready-made text. `SimulatedWriter` joins all three on one text field as the app joins them, and `WholeDocumentTypingTests` types 23 long, messy documents through it (an email, chats, Markdown, a prompt with paths and flags, lists, quotes, a paragraph of 1,200 characters, words put in the middle of a long text) with picks, clicks, arrows, deletes and a paste, and compares the whole text at the end. Each is typed in four sessions: steady, fast, into an app that shows everything 120 ms late, and into one whose delay changes from key to key. `CotabbyTests/Scenarios/Documents` holds them; a new file is a new case. They found three bugs, all in apps that are late. *Return in a note:* the new line is followed as if the field were empty, so no read of the whole note ever matched, the first one was believed however old it was, and the keys stayed a letter or two short for the rest of the line: slips on it were not fixed and a later fix could double a letter. The read is now placed under the old line (`TextFromKeys.placeNewLine`). *After a message is sent* in a chat app that is always a key behind, the place of the caret was never learned and the whole next message had no strip (63 of 74 letters in the test; now 2). *A pick right in front of a word*, with the app a key behind, was refused as one inside that word. The engine also has 279 everyday slips (`cases-everyday-slips.txt`) and 384 correct words that must stay as they are (`cases-left-alone.txt`), both part of `Tools/check.sh`.
- **Recent words, continued (0.4.31).** A word you keep by undoing a fix goes on the list at once, and one wrong fix accepted for it earlier no longer keeps it off for good. `studied` does not take the slot from the model's `studying`; a word that merely starts with the model's (`inventory` for `invent`) does, which on 10 recorded days was the word finished 673 times against 97. When the newest match is a dictionary word the model did not rank, the next one is tried instead, so a term typed before it still comes forward. A never-suggested word no longer leaves the strip one word short. *The record:* an address or a link listed in My Words and shown on the strip is written as its outline (`a.a@a.a`), never as itself.
- **Recent words keep slips out and lead only where they help (0.4.31).** Since 0.4.29 the last 50 uncommon words you finished (Settings → My Words → Suggested Lately, `RecentWords`) put the newest one that fits in the Tab slot from the third letter. Three things went wrong. *Slips were learned.* Every finished word went in, so a misspelling typed once (`definately`) led the strip for its first letters and Tab typed it back, even after it was fixed. A word now stays out when you corrected that spelling before, when the spelling engine fixed or offered a fix for it since launch, or when the dictionary lacks it and the system checker calls it a typo, the first time you type it in a launch; the second time it goes in, so your own acronyms and terms still do. A correction (a bar pick, a fix kept, a word retyped) takes the slip out of the list (`WordListLearner`). *The wrong word led.* On the 0.4.30 record the rule put the wrong word first about twice as often as the right one, nearly all of them dictionary words the model had not ranked (`financial` over `fine`). A dictionary word now comes forward only when the strip already holds it; a term, a name or a username the dictionary lacks still comes forward from outside it, which is what the list is for. Replayed over three recorded days counting only letters where a strip was drawn, the old rule saved -0.06% to +0.05% of keys and made 95 words cost more; this one saves +0.05% to +0.10% and makes 29 cost more. The earlier +2% had counted letters where no strip was up. *Capitals were lost:* `GetPerson` came back as `Getperson`; the list now keeps your latest spelling of a word with capitals inside it. Also: a number, a dash or a word in brackets no longer counts as a finished username or address, and noticing one no longer reads the whole text of the field on every key.
- **My Words stops asking about short words (0.4.22).** Three corrections to any word brought the "Add to My Words?" card, also for `the`, `this` and `from`. A listed word helps through the strip, and the strip is used for what it saves: a word with five or more letters still to type was picked more than half the time, one with three or fewer under 6%. The card now comes for words of six letters or more; shorter ones can still be added in Settings, and are helped by the rule above.
- **A whole-app review before 0.4.22, and what it changed.** Fifty reviewers each read one part of the app for bugs and small annoyances, and a second reader tried to knock down each finding: 55 findings, 37 stood, and each of those was then checked against the code by hand before anything was changed. Fixed, each with tests: (1) a period or comma typed right after a pick was put after the pick's space (`necessary .`) in every app that publishes keys late, and after any slow read, because the read that decides came back without the space; it is now decided from the pick itself, and the leftover check carries on for the word with its mark (`tthe. ` is repaired too). (2) A Space typed after a pick and a click elsewhere was swallowed as "the habit Space after the pick"; a click on the page ends that, and so do five seconds. (3) Right arrow at the end of a line with text on the next line moved the strip's highlight instead of the caret. (4) A fix made before a comma or period was never tracked, so undoing it taught nothing (this is what tells the short-slip rule above to stop). (5) A Tab on the spelling bar typed nothing when the app had not yet published the last letter of the word; the field is now read again up to three times, 60 ms apart, and a pick that still types nothing is written to the record (`pickMiss`, `what` `bar`). (6) A colon typed right after Backspace or an arrow opened the emoji picker inside a word (`mee:`), and the picker then took Tab; the same for `/` and macros. (7) After five suggestions were cut from a longer list, the word just written was removed, leaving four. (8) One rate-limited answer from the cloud spelling judge switched it off until relaunch. (9) Settings parsed the whole training file on the main thread to count sentences; it now counts on the bytes. (10) The export put a fixed word back over its first occurrence in the sentence (`the cat said teh dog` came out as `teh cat said the dog`); it now goes by the place the decision step recorded. (11) A tap switch-off was noted while Cotabby was paused or in a password field. Left alone on purpose: a Tab is still taken before the pick is known to be typeable (re-posting it to the app would move the focus there, which is worse than a strip that hides), and findings in the ghost-text, download, screenshot and caret-geometry code that could not be reproduced here are in the handoff notes, not changed on a guess.
- **A fix is typed in place of your Space, so an app's own autocorrect never gets the word (0.4.23).** Until now the Space that finished a misspelled word went to the app first and Cotabby's fix followed it. An app with an autocorrect of its own (Teams, a browser's editor) could change the word in between, and Cotabby's first Backspace then took the app's change back instead of deleting a letter: `tthe`. 0.4.22 repaired that after the fact and asked you to switch the app's autocorrect off. Now, when the fix is already decided as the Space arrives (the spelling work runs while the word is typed, so for a known slip it is), Cotabby keeps that Space from the app and types the fix and the space itself, as one edit. The app never sees the misspelled word finished, so there is nothing for its autocorrect to act on, and the fix lands one key sooner. Nothing to set up, and the Teams setting can stay as it is. When the fix is not ready at the Space, or Cotabby cannot vouch for the text from your keys (after a click, a paste, an arrow key), the Space goes to the app as before and the earlier routes and the repair still apply. Which route typed each fix is in the training record (`fixRoute`), so a week of use says how often each one ran in each app and how its fixes landed.
- **A second whole-app review, for 0.4.23.** Fifty fresh reviewers, a second reader on each finding: 41 stood, 24 were knocked down. Fixed, each with tests. *Tab and the strip:* (1) a Tab on a word that your next letter had just ruled out typed nothing and hid the strip; it now types the word when it still completes what you typed, and otherwise leaves the strip up with the words that do, so the next Tab works. (2) Two Tabs in quick succession could run the same pick twice; the second waits for the first. (3) A pick that found the field resting after a slow read was read too early and given up; it waits out the rest. (4) A Space pressed long after a pick was swallowed as "the habit Space after the pick"; that holds for five seconds. (5) After a click with no strip showing, the strip kept completing from the text before the click. (6) The strip's language model was asked twice for the same text when two keys arrived before the first answer. (7) `SDK` now offers `SDKs`, not `SDKS`; in a sentence written in capitals it is still `SDKS`. (8) A closing curly quote typed after a pick goes before the pick's space, like a period. *Fixes:* (9) a fix you deleted and typed over before the app had shown it could be made a second time. (10) A known slip written with a capital in the middle of a sentence is left alone, since it may be a name (`shure` is fixed, `Shure` is not; at the start of a line it still is). (11) Pasted text that ends in a slip is not fixed: you did not type it. (12) A key held down started a read of the field for every repeat. (13) Fixes are not typed while a Japanese, Chinese or Korean input method is composing. (14) The spelling bar stayed up, and kept taking Tab, after its word had been deleted. (15) A Tab on the spelling bar while another edit was still landing typed nothing; it is tried again, and recorded as `notTyped` if it still cannot be typed. *Under the hood:* (16) your word list and phrase counts were written to disk on the main thread after every sentence; they are now written in the background, in order. (17) A browser that answered the caret position with a non-number while scrolling sent the strip to the corner of the screen. (18) With "Hide Suggestions on Typo" switched off, the correction settings it hides in Settings kept running; the sentence check now follows that switch. Looked at and left for now, with the reasons in the handoff notes: findings in the ghost-text accept key, the sentence check (off by default), the emoji picker in terminals, and the cost of spelling guesses in the middle of long words, which needs a measured design, not a patch.
- **A third review, of 0.4.23 itself before it went out.** Fifty more fresh reviewers, a fifth of them on the new code above: 31 findings stood, 15 were knocked down. Fixed, each with tests. *The strip:* (1) after a Tab on a word, a strip that had been held back for the language model's answer was drawn a moment later over the strip for the next word, showing the completions of the word just picked again; a Tab on those typed nothing. Any strip that is drawn now cancels one still held back. (2) Two English words the word table had never counted (`misbehaves`, `gracile`) within four words were taken for another language and the strip went silent for the next four words; the whole dictionary is now asked. (3) A heading in capitals put every suggestion on the line under it in capitals. (4) A double-click on a strip word typed two words. (5) A look-ahead the model dropped was never asked for again, so that word's strip waited a full pass. *Fixes:* (6) a fix made at the very start of a chat message was read as undone when the next message began with the same slip, and that slip was then left alone for good; a sent message now ends the wait for a verdict. (7) The check for a letter left in front of a fix gave up when the app showed the word arriving one letter at a time behind the leftover; it now waits for the whole word and repairs it. (8) A spelling-bar pick tried again after the writer had typed on could delete the new letters; it is given up instead (`keyFollowed`). (9) Keeping your own word from the bar in the middle of a word types a space; your own Space after it was then a second one. (10) Words on My Words were still flagged and fixed by the spelling engine; a listed word is now spelled right by definition, in any casing, and while it is being typed. (11) A known slip with a capital behind a list mark (`- Dont`) is fixed like any first word of a line. (12) The wrong-word check lost its context after a curled apostrophe (`don’t no`). (13) An emoji picked while the app was a key behind left its opening colon in the text. (14) Learned words still on their way to disk are written before the app quits. (15) The check script no longer reports PASS when the strip's real-model tests could not run. Known and accepted for now: while a word is typed and no strip is showing, the tap that can keep the Space is installed for the fix above, so those keys wait for Cotabby's main thread as they already do whenever a strip is up; the handoff notes say how to measure it from a recorded week.
- **A fourth review, same release.** Fifty more fresh reviewers on new lenses (where the strip goes silent, the newest fixes, the data tables, what is learned, the test tools): 34 findings stood, 26 were knocked down. *The one that matters most:* the strip switches itself off when the writer seems to be typing another language, and a misspelled English word is in no English list either, so two slips left standing among the last four words (`it was wierd and shuld `) silenced the strip for the next words, for exactly the writer who needs it. Measured on a week of this fork's own typing, that rule silenced between 1% and 5% of all words, in 5% to 21% of sentences (the low figures are for the text as finally corrected, the high ones for the text as first typed; what the strip saw lies between). No cheap test tells a slip from a foreign word: in the 82,000-word dictionary nearly every common Spanish, French or German word has an English word one letter away, as a slip does. So the rule now asks for three unknown words in the last five (two in four still, for words in another script), which cuts those silences about fivefold and catches another language one word later. *Also fixed, each with tests:* (1) Escape on the spelling bar left no strip until the next key. (2) An answer from the language model for the word before made the strip draw early in the table's order and re-order itself a moment later. (3) The writer's own phrases were forgotten oldest first once twenty thousand were held, and the oldest are the ones used every day (the start of a sentence, `the`, `to`): those went back to a count of one every few sentences. The least used go now, a tenth at a time. (4) A one-word message (`thx `) followed by another message taught Cotabby that its first word was the correction, and three such starts made it an automatic fix. (5) A word on My Words could still be asked about as the wrong word (`whether` / `weather`). (6) A word typed straight after a mention chip or an inline picture was neither fixed nor completed. (7) An emoji picked after a Backspace in its name could delete the text before the colon (a regression from the third review's fix, caught here). (8) A click while a strip was held back let it be drawn at the old place. (9) Option held past the longest wait typed a next-word pick as Option symbols; it types nothing now. (10) Reset All Settings left Hide From Screen Sharing as it was. (11) The on-screen autocorrect case could pass with the test view's own autocorrect doing all the work, and the pick-rate summary counted spelling-bar misses against the strip. New in the training record: `tap` `holdOverdue`, each time the hold on typing during one of Cotabby's edits ran its full second and a half.
- **A fifth review, same release.** Fifty more fresh reviewers: 34 findings stood, 21 were knocked down. *The one that matters most, and the likeliest cause of "I pressed Tab and nothing happened":* the strip for your latest letter waits a moment for the language model before it is drawn, so for that moment the strip on screen is the one for the letters before. Type `rep` and Tab in one motion and Tab landed on the strip for `re`, whose first word (`really`) no longer fits `rep`: the key was taken, nothing was typed, and a second Tab typed the first word for `rep`. Now the first Tab does that itself: a Tab on the first word, with no arrow pressed, types the first word for the letters you have typed by then, as long as you are further into the same word (after a space it types nothing, because no one has seen the words for the next word). A pick of one particular word (Option and a digit, a click, an arrowed slot) is never swapped for another. Each such Tab is a `pickTop` note in the training record, so the next export says how often this was the cause. *Also fixed:* a mention or inline picture in a chat box is once more left alone by every fix (the fourth review had it read as a space, and a space after a word is something a fix deletes and types again); a possessive with its apostrophe (`parents'`) is no longer offered the word without it; function names and brands with a capital inside (`getUserName`, `iPhone`) no longer count towards "this is another language"; `macOS` stays `macOS` at the start of a sentence; a word behind an opening bracket (`(teh`) is checked, one in quotes still is not, since it may be quoted for its spelling; nothing is offered for the letters before a caret that sits inside a word (`brox|wn` became `brownwn`); the emoji picker deletes exactly the letters you typed, never a count read from a field that may be behind; granting Input Monitoring takes effect without a relaunch; Tab is left to a Japanese, Chinese or Korean input method while it composes; a curled apostrophe stays curled in a pick; the point in `2.1` no longer ends the sentence for the strip's context; the strip reads the end of a long unpunctuated text instead of all of it on every key, and the "could this still become a word" check on every letter no longer builds a full list of corrections to answer yes or no. *The training record kept less than it promised to leave out:* a word typed after a web address was saved with the address's path as its text before, and a word kept or picked on the spelling bar inside an address (`example.com/recieve`) was saved with no check at all. Both are closed, and an address without `https://` now counts as one. *The on-screen test runner was passing runs it had not made:* on a development build it moved the only sentence model aside, so every sentence-model case was skipped; it looked for the strip tool in a folder nothing builds; and its summary showed neither. Skips are now `NOT RUN` lines and the run does not exit clean with any of them, or when the app was replaced mid-run. Left for later, with reasons, in the handoff: the spelling decision made in the observing tap ahead of the consuming one, punctuation right after a bar pick in a slow app, two-letter words that can never be kept.
- **A sixth review, same release.** Fifty more fresh reviewers: 45 findings stood, 14 were knocked down; 33 are fixed here. *Around Tab and the strip:* Option held on a digit a moment too long made macOS repeat the key, and the repeat hid the strip under the pick that was waiting for Option to be let go, then went to the app as a symbol: the word was lost and `¡` was typed. The repeat is now kept from the app and the word is typed once. A word typed in full whose accent is stored as its own character (`café` in some web editors) could not be given its space with Tab; it can. While a Japanese, Chinese or Korean input method composes, the arrows, Option and a digit, and a click on a word are left alone as Tab already was, and no strip is drawn for the letters being composed. Tab pressed after the space that finished a word, before the strip for the next word is drawn, still types nothing (nobody has seen those words), but it is now recorded apart as `wordFinished`, so the next export says how often you outrun the strip there. A `pickTop` note is written only once its word was really typed. Backspace over the space after a word no longer waits for the language model again: the answer for that word is kept. A mark typed right after a pick is not typed into another field you clicked into meanwhile. A strip left up over a field that stopped taking suggestions is taken down. *Words:* `i` and `i'm` typed in full are offered as `I` and `I'm`, so the pick capitalizes them; a word started straight after a mention is completed; a word against a long dash (`done—teh`) is checked; a fix after an opening bracket at the start of a sentence gets its capital; `sez` and `larf` are no longer changed to `says` and `laugh`; a shortcut you set up in macOS Text Replacements (`omw`) is left for macOS to expand, where Cotabby used to fix it to another word first; a completion of a word on My Words is no longer thrown away as a misspelling; a fix you undo three times in a row stops being made for you however many times you made it before; a real word the sentence check said fits is not sent to the hosted judge after all. *Smaller:* an arrow with Shift or Option closes the emoji picker and goes to the app; granting Screen Recording takes effect at once; clearing what was learned no longer leaves an empty file behind two seconds later; the auto-fix setting no longer promises a bar when Offer Corrections is off. *The training record:* a file path (`~/work/notes`, `src/app/main`) counts as machine text like a web address; the text kept before a word is cut at a whole word, so a long line can no longer begin in the middle of an address; a My Words offer and a `pickTop` carry the text before their word, which is what places them in their sentence in the export. *The on-screen test runner* gives up after a day locked instead of running on a locked screen, no longer restarts the whole suite when the test view cannot switch its autocorrect on, and lists the cases that did not apply as `NOT CHECKED`. *Left for later, with reasons in the handoff:* the caret rectangle a few Electron apps report without an anchor (cannot be tried on this Mac), a pasted sentence learned as your own when a space follows the paste, Escape's hold surviving Select All, Option+Space, an accept key rebound to a chord with Option, and four settings and menu texts that need looking at on screen.
- **A seventh review, same release.** Fifty more fresh reviewers: 36 findings stood, 18 were knocked down; 27 are fixed here. *Around Tab and the strip:* a pick key held down is now known by the key and not by the strip, so Tab held a moment too long no longer picks a word at every repeat, and Option held on a digit past the pick's wait no longer types the Option symbol into the text. When macOS has switched off the tap that keeps a key from the app (it does that after the app answered late), a Tab the strip took has reached the app as well; the word is no longer typed on top of it, and the record says so (`pickMiss`, `keyReachedTheApp`), so the next export shows how often that is the Tab that "did nothing". A mark typed after a pick in a message box that grew a line (the picked word wrapped) was taken from the app and typed nowhere; it is typed now, and a click into another field in that moment still gets nothing typed into it. A Space pressed from habit after that mark no longer leaves two spaces. A strip left up when an input method was switched on from the menu bar comes down at the next key, and the Space after a pick is the input method's there. *Around fixes:* a slip before two hyphens is left alone where the field may hold them as one dash (the count of Backspaces took the space before the word: `tothe—`); `(vs.` and `"e.g.` are read as the abbreviations they are, so the word after them gets no capital; a capital behind an opening bracket at a sentence start no longer turns an automatic fix into a question; `tuf` is no longer changed to `tough`; a text-replacement shortcut that is a real word gets no real-word question; a word typed in front of a fix that still stands is not read as the fix replaced, which used to take a habit down. *Around what is learned and recorded:* a line pasted with Command+V and sent is not learned as yours, nor written to the training record, until you have typed ten keys after it; a name said twice in one sentence counts as written once; `he/she/they` and a date like `12/09/2026` no longer make a sentence "machine text" that is neither checked nor recorded. *Smaller:* dots that trail off (`Wait...`) start no sentence for the strip, as for the capitalizer; the strip and the spelling bar stay on the display the caret is on when it sits behind the Dock; a colon typed after Shift+Arrow closed the emoji picker does not open it again in the middle of a word; a model answer that arrives late no longer replaces the exact numbers already in hand. The training summary no longer calls a word "never listed" when an earlier strip showed it, and keeps the spelling bar's misses apart from the strip's. The on-screen suite's busy-app and stalling-app Tab checks now fail on a doubled letter or a word typed twice; anything that was not a tab and not the untouched text used to count as a pick. Left as they are, with reasons in the handoff: an apostrophe after a pick (`Sam 's`), a letter typed within a tenth of a second of the mark, a capital after `100.` or `No.`, a curly apostrophe in a fixed contraction, the two findings about a field that reads "text selected" for a moment, and a model refinement that overwrites a newer one until the next pass. One finding was wrong: the on-screen suite does restore your settings with their types, checked on a scratch settings domain.
- **An eighth review, same release.** Fifty more fresh reviewers: 43 findings stood, 16 were knocked down; 30 are fixed here. *Around Tab and the strip:* two words picked with Tab one right after the other, in an app that reports text late, used to give up the check on the first pick, so a doubled first letter from it (`pphysical is`) stayed in the text; the check is kept now and the repair covers both words. A second closing mark after a pick (`).`, `?!`) is moved against the first; it used to land behind the space, `(see above) .`. The mark is no longer typed where a click put the caret while it waited, even when the field could not be read again in time, and no longer dropped because one read of the field in between found nothing. The Space swallowed after such a mark no longer carries over into another field. No strip of English words is drawn over an input method that is composing. *The spelling bar* got the three guards the strip got last round: the key that picked a fix, held a moment too long, no longer types into the app at every repeat; a fix is not typed after a Tab that also reached the app (recorded as `pickMiss`, `keyReachedTheApp`, `bar`); and while an input method composes, Tab, the arrows and Return are its own. *Emoji and macros:* after any key that closes the panel and moves the caret (a plain arrow with nothing to move along, a shortcut, Option+Backspace) or a click elsewhere, a `:` or `/` typed in the middle of a word no longer opens the panel again. *Around fixes:* a word in front of two hyphens is not offered a fix that could not be typed; a quote that opens the next sentence (`He left. "then`) no longer hides the sentence start from the capital and from the automatic fix; `Really?..` is followed by a capital, as on the strip; a slip typed again in front of a fix that still stands is not the fix undone, and `them` after the caret is not `the` still standing; a fix made before a message box grew a line is still settled afterwards, so undoing it is learned. *Around what is learned:* a misspelled name that was trusted after being written twice is forgotten the moment you correct it, and is no longer offered for the right spelling; a pasted line that stays in the field after Return (an editor, a note) is not learned at the next read; a held key counts as one key toward making pasted text yours; a path in brackets, in quotes or at the end of a sentence is still a path, so the sentence is neither sent to the sentence check nor recorded. *Smaller:* the strip shows five words, not four, when the table lists two spellings of one word; a word you chose to keep no longer makes ghost text disappear; a key held back during a fix cannot be acted on twice when its first notice arrives late; the release script refuses to package an app without the word table. The on-screen Tab checks now also fail on a word typed on top of its own letters (`repreport`), and the unit test that ties Tab to the ring fails when no strip is drawn in a message box at all (it passed). Left as they are, with reasons in the handoff: four findings about wording on the welcome and appearance screens (they need the screen, which was locked), a paste made from the Edit menu (no key to see), a relative path with one slash, a capital after a bracketed citation number, a fix read as replaced in an app that reports no text after the caret, a lowercase word on My Words at a sentence start (the list also holds ordinary words, which want their capital), the offer card staying up when you leave the field, and the dev build sharing its learned files with a build named Cotabby. One finding went against a rule this fork tests for on purpose (corrections made while an offer card is up do not count toward another offer) and was not taken.
- **A ninth review, same release.** Fifty more fresh reviewers, this time asked only about the two things that still trip a writer up: a strip that shows a word and a Tab that does not type it, and typing, deleting and typing again. 33 findings stood, 29 were knocked down; 25 are fixed here. *Tab keeps its promise:* text that changed while nobody typed (a sent message, a cleared field, a click somewhere else) left Cotabby without its own record of the text until the app reported again, and in an app that reports late the next line typed in one go got no strip at the key and no fix at the Space; the record is now taken from the field once it has been quiet for 0.4 s, and at once when the field reads empty. A Tab on a strip whose letters the app had since changed in a harmless way (a straight apostrophe curled earlier in the line) typed nothing; it types the word when both texts end in the same word. A Tab that cannot type the word no longer just takes the strip away: the strip is redrawn for what the field holds, so the next Tab works. A read taken while keys were landing (caret from before the last letters, text from after) is no longer read as a caret inside a word, where Tab is given to the app. A strip that follows a pick is not reordered once it has been on screen for 200 ms, and a strip that arrives while you are arrowing along the row does not take the ring back to the first word. *Typing over what was deleted:* Backspace on the word a spelling bar is about takes the bar down at the key (it used to stay for up to a third of a second, keep the strip away and take a Tab that could type nothing); deleting back to a finished word is no longer treated as finishing it again; letting go of a held Backspace draws a strip for what is left; Escape's silence ends when you delete back to a word boundary or click; a click or Escape tells the emoji and shortcut pickers that the caret moved, so a `:` typed inside a word after a click opens nothing. *Smaller:* a line sent with Command+Return is learned from like one sent with Return; a short line typed after a pasted one is learned; a word after a closing quote and a space gets no capital; a slip after a closing curly quote or bracket is still seen as mid-sentence; a fix in a box that got a new element and then a new number is still followed; Zed, Android Studio, BBEdit, TextMate and CotEditor count as code editors. The on-screen suite's checks for a slip mid-word now accept the strip or the bar, whichever answers, since the strip lists the near miss and the bar is then held back.
- **A tenth round, from six days of the writer's own record (same release).** Twelve agents: six took the record apart, six read the code with its numbers in hand. The record held one failed pick in about eight hundred, so a pick that runs lands; what the writer meets is a Tab that never reaches the pick, and the record had no line for that. *Tab:* a key pressed while a picked word was still on its way (Tab again for the next word, or the next letter, queued behind a slow read) was counted as one of Cotabby's own keys and dropped unheard, so that Tab went to the app with the ring on a word; only keys carrying Cotabby's mark are counted now. The strip stays good for Tab for one second after the five-second idle hide, for the writer who was still reading it. When macOS switches a key tap off, the strip is marked stale and its record of the text is taken from the field again, where it used to stay up looking current. A tap that could not be made is asked for again at every key, and a Tab taken with no tap in place is no longer typed on top of the tab the app got. The on-screen run in a slow test app then showed three more ways a Tab got past a strip, all from one read of the field going wrong while the writer typed. An app that misses its 50 ms on one question let the one-line field next to the message box answer in its place, so for that moment the strip stood in "a one-line field", where Tab is the app's: such a stand-in is no longer believed, and Tab now does what the ring on screen says whatever the last read claims. A letter the app showed before Cotabby's turn to hear its key was taken for a letter after the caret, and the strip came down one key before Tab. A read that was both behind the keys and had its caret from even earlier made a pick type nothing. *Fixes:* deleting an automatic fix and typing the word again in the same place leaves it alone (a fix made twenty times or more was typed again, up to three times); building on a fix (`the` made into `they`) or writing another word altogether no longer counts against the fix; when a long-standing fix is halved after a stray replacement, the slip's other readings are halved with it, so one slip fixed 64 times does not go back to asking. *The record:* a Tab pressed within two seconds of a strip going is written down with the word and the reason the strip went (`tabPassed`), and the three reasons that used to share one sentence each have their own; a decision looked at twice is written once (three fixes in ten were there twice).
- **An eleventh round: fourteen agents, six on the record and eight on the code (same release).** *After a dot:* the strip now offers the next word right after a dot, as it always did after a slash, a hyphen or an underscore, and after an opening quote or bracket that follows a space. `name.` offers what follows `name`, with no capital. It used to offer nothing until a letter was typed, on the reasoning that most dots end a sentence; the strip then went away for one key at every sentence end and came back at the space. A web address, a file name, a number and dots that trail off still offer nothing. *Keys the app already has:* when macOS switches the consuming tap off for answering one key too late, that key is still handed to the tap afterwards, and the tap acted on it as if it could be kept back. A fix typed "in place of the Space" then stopped one Backspace short, because the app had the Space (`tthe`); a key held for replay behind an edit was typed twice. The tap now only hears such a key. Keys pressed while the tap was off are heard after it is back on; they are told apart by their time stamp, so a Tab the app has already acted on no longer gets a word typed on top of it. *A fix that lost its turn:* when keys arrive in a batch (the main thread was inside a slow read), the next letter was heard before the Space's fix was typed, and hearing it threw the fix away: no fix, no capital, in exactly the apps that are slow. The letter now waits behind the fix. *After Return:* the text is followed as empty instead of unknown, so the first word of the next message has its strip from the first letter in an app that has not yet reported the sent line, and a late read of the old line is waited out instead of believed. A fix is typed from the keys only once the field has shown what Return did. Shift+Return is followed as a line break. *Deleting:* Option+Delete of a plain word is followed (it made the text unknown, so the word typed in its place had no strip until the app reported it), and Escape on the strip ends with a word cut by Option+Delete or Command+Delete. After Escape on the strip, the spelling bar does not come up for the same word at the next pause. *After a fix:* the next word's strip is drawn the moment the fix is typed. In the record half the words after a fix had their strip more than 100 ms late, against 2 in 100 otherwise. *Field reads:* a stand-in element is judged by the system's focused element, not by a field number the stand-in itself had just changed, so one of another kind is turned away and a redrawn copy of the same field is believed; reads of an element's attribute names count as unanswered when the app misses them. *Bar pick:* Tab on the spelling bar waits as long for a slow app as the strip does (about 1.2 s, was 0.18 s) before giving up.
- **A twelfth round: thirteen agents, five on the record and eight on the code, three of them set to break the eleventh round's fixes (same release).** *What the review of those fixes found.* A key held behind a fix was any key: a Backspace was replayed against the fixed word and cut it in the wrong place, and a Tab picked from the next word's strip, which the fix had drawn after the Tab was pressed. Only keys that type on are held now; the others are acted on at once and the fix is given up, as before. The Return guard was lifted by a read that was still a letter short of the sent line, which let a capital into the middle of a line; such a read now says nothing. The strip for the first word after Return was drawn where the sent line ended; it is drawn where the caret stood the last time this field was empty, or waits for the read. *At a dot:* the strip is drawn from the table alone (asking the language model there was a second pass at every sentence end, thrown away at the space), and not after an abbreviation or an initial. *A Tab lost in a batch:* the panels' answer for a key was kept in one slot, so when a Tab and the next letter were both heard before the consuming tap's turn for the Tab, the letter's answer replaced it and the Tab went to the app while its word was being typed. One answer is kept per key. *The wait for the language model* is counted from the first key held, once per word: it used to start over at every key, so a writer typing faster than the wait had no strip for the whole word whenever the model was slow. *Typed right after a click or an arrow key:* the text is unknown until a read, and in an app that reports late the first read shows part of the burst. Believed, it left the text a letter or two short until the next pause, and a pick or a fix counted its Backspaces on that (the doubled first letter). What the keys typed since is now remembered, and a read is believed when it ends with all of it. A read with a selection is not settled on. *A letter typed after the word it belonged to:* the on-screen run of this round left `thereport p` for `the rep` and Tab, once in six. The listening tap had acted on the `p` and on the Tab before the consuming tap was handed the `p`; the Tab's pick began holding typing, and only the last key was remembered as already acted on, so the `p` was kept back and replayed after the picked word. Every key acted on is remembered now. *Option+digit* in the second after the idle hide picks its word, as Tab does, where it used to type a symbol. *Refuted:* that key time stamps are in another clock's units (the record's key delays are non-zero four times in ten, which they could not be).
- **A thirteenth round: fourteen agents, five on the record and nine on the code (after 0.4.23).** *What the review of 0.4.23's own fixes found.* A read was believed only once it ended with every key typed since a click, an arrow or a move to another field. In an app that publishes later than the writer's next key no such read comes inside a burst, so the first words typed after a click had no strip and no spelling check until a pause. A read that shows the first two or more of those keys now tells the text: it is that read and the keys it does not show yet (`TextFromKeys.catchUp`). A Delete past everything typed since the click used to switch the protection off; reads now wait for the pause there too, which closes click, Delete, retype. A Backspace inside a word whose wait for the language model had run out brought the wait back. A read of the line Return had sent pulled the next line's strip back to that line's caret, and an empty read took the first letter's strip down. The caret remembered for an empty field is forgotten where Return adds a line. *Fixes that taught nothing.* One automatic fix in five got no verdict, and those were wrong four times as often as the rest. Four ways of losing one are closed in `AutoFixOutcomeTracker`: a fix that makes two words of one (`alot` to `a lot`) was never seen standing (20 of 20 in the record); a fix to the last word of a message was dropped when the field emptied (24, all right); a read short of the text before the fix dropped it; and so did any change to an earlier word, such as the app capitalizing the first word. Undone and replaced still need the fix to have been seen. *Speed.* Return learned the sent line inside its own key: spell-checking every word and running the proofreader, tens of milliseconds before Return reached the app. It is learned a quarter of a second later, and not while keys are coming. The wrong-word check ran twice for every correctly spelled word, and the search of recent sentences three times per prediction; both answers are reused. *The record.* A Tab that finds no strip now says which part of Cotabby took the strip down (eight callers shared one phrase) and where in the sentence it was. *Read and not changed.* Lowering the bar for automatic fixes (the band below it is right about 86 times in 100, against 99 above); learning from a strip pick over a slip (nine pairs in ten never recur, a fifth of the slips are real words).
- **The arrows move through the strip's words in a note, not only at the end of a field.** Reported from a notes app: the arrows did not move through the choices. They did, but only with nothing at all after the caret in the whole field, which is nearly always true in a chat box and nearly never in a note with text further down. There the first Right hid the strip and moved the caret. Right is now the strip's at the end of any line; with a line below, the highlight does not go round at the last word, the strip steps aside and the caret moves on to that line, so a caret that was meant to move is held for at most four presses. Once Right has moved the highlight the writer is choosing, and Down and Up step forward and back as Right and Left do. Before that Down, Up and Left stay the app's (in a chat box Down may be picking from the app's own list), and so does any arrow with text after the caret on its line. An arrow the strip took that reached the app as well (the consuming tap was switched off) takes the strip down, where the highlight used to move over a caret that had moved too. *Found by the same review:* the third Tab of a quick chain gave up the check of the first pick, the only one in the chain that deleted letters, so a doubled first letter from it stayed; the check is now kept for as long as it can still retype what followed. *Found on screen before the release:* the first word after a pause could keep its small first letter or its slip. The tap that holds a Space back for a fix is let go when the keyboard has been quiet, and is made again at the next key. A first word typed faster than that (or while the app was busy reading a slow field) had its Space on the way to the app already, and the fix was left waiting for a Space that never came past. The question "can this key still be kept back" is now answered for the key itself, so such a fix is typed after the Space as it was before 0.4.23, and the tap stays for five quiet seconds, not one.
- **A fourteenth round: fourteen agents, six on the record and eight on the code, three of them set to break 0.4.24 (for 0.4.25).** *What the review of 0.4.24 found.* The catch-up after a click built on one read, and one read cannot say how many of the typed keys it shows: a field that ended in `to` with `tomorrow` typed after the click read as "two keys shown" while it showed none, and a read ending in all of `haha` as one showing two. Either left the text wrong for the burst, which is the doubled letter. It now takes two reads, the second being the first with typed characters added in order (`TextFromKeys.catchUp`): one more key before the first strip, and nothing is guessed. The fix-outcome tracker gave false verdicts four ways. Any empty field confirmed a last-word fix, so Select All and Delete on a message a wrong fix had spoiled counted for that fix; it is confirmed only by a line Return was pressed on, with the fix still in it. A reworded neighbour (`most of` made into `more for`) read as one word edited and the fix replaced, which took the habit down and taught the opposite fix; a move is now followed only to where the fix still stands. A fix waited without limit behind a shortened text, so the same slip made again after a rewrite was that fix undone; it waits one word back and no further. And an empty read that was only behind the keys forgot a fix typed from the keys. The line Return was pressed on is forgotten once the field says it is gone, and by a click or another field. A sent line waits up to ten seconds of unbroken typing to be learned, not two. *Speed.* The training record checks that it is switched on before it scans a sentence (it did the scan for every word with the record off), and the sentence for a Tab note is cut out only if a Tab comes. *The record.* A Tab that goes to the app with a strip on screen is written (`noRing`, with whether Tab is the field's own there or the field had changed since the strip was drawn), and so is one pressed while a strip waits for the language model. *Measured and not changed.* Fixing without asking just under the bar (within 0.08, one edit, four to six letters, one clear candidate), replayed over the six-day record: about 33 more right fixes and 3 wrong, each wrong one a different real word in the sentence (`lonly` made `lonely` where `only` was meant). Refusing it when a second word is one edit away left 5 right and 2 wrong. Neither is good enough. The Teams gap in spelling decisions was 0.4.18 only (a non-breaking space after the Space key) and is gone in 0.4.22. Capital-only fixes are right 98 times in 100. *Found by the on-screen run of this round, and older than it.* In the window that stalls on a read now and then, Tab typed nothing in 3 rounds of 6, with the word on the strip and the field exactly as the strip was drawn for. A sweep of 30 rounds with the stall rhythm shifted caught it twice more, this time with the reason in the log: the last read before the Tab showed the same field with nothing before the caret, 0 characters against the 23 the strip stood for. A read is several questions to the app, and when one goes unanswered the text put together from the rest has a hole that nothing marks. Two changes. `FocusTracker` does not believe a capture the app left partly unanswered when it shows the same field with the text gone from a side of the caret that had some (`UnansweredReadGrace.believesText`); the next capture, a few milliseconds on, is believed. And a pick whose strip a read confirmed reads the field again when the latest read no longer shows the strip's text, where it used to end with "the field changed" (`refreshIfStale`); a field that really holds other text still gets nothing typed. A refused pick now says why in the log, in counts and yes-or-no answers. *Then the review turned on that fix.* Three things were wrong with it and are corrected. It doubted any capture with an unanswered question, including one about where the field is on screen, so a real Return or select-all-and-delete in a busy app stayed unseen for up to 1.2 seconds: a snapshot now says whether its text was put together from answers alone (`textIsWhole`), and only a hole in the text is doubted. The second read could not be made at all in the rest that follows a slow read, so the pick was still given up there: when the last read lost text the keys still hold, the pick is typed from the keys (`heldByKeys`). And the keys could be set back to a snapshot that had been kept through a doubted read (`lastReadWasNotBelieved`). *A pick from the spelling bar* counted its Backspaces against the last read even when the writer's own space had not been published yet, and never told the strip what it had typed: it now counts on the keys when the read is behind them, types nothing when the keys cannot tell the text, and tells the strip the text it leaves (`onPickTyped`). *A key inside a fix.* One line of an on-screen run came out with a letter between the two Backspaces of a capital fix (`it is` as `iIt i`). Typing is held while a fix goes out, and the hold ended when posting the fix was expected to be over: so many keys, so many milliseconds. The posting queue ran late, the hold ended after the first Backspace, and the next key went through. The hold now lasts until the consuming tap has seen every key of the fix go past (`ownKeyDownsStillToPass`), and the poster's clock is no longer "drained" while a batch is still with its queue (`SyntheticKeyDrainClock`).
- **A sixteenth round: twelve agents, four on the record and eight on the code (after 0.4.25).** *Keys held during a fix.* A key held back while a fix was being typed is posted again when the fix is through, with the time of its first press. Two things went by that time. The key had been marked heard when it was first held, so when the consuming tap was handed the replay first it asked the strip about a Tab the strip knew nothing of: the Tab went to the app and the word was typed on top. And a tap switched off and on again during the hold counted the replay as a key the app already had: its pick was dropped and the key swallowed all the same, so Tab typed nothing. A held key now leaves no mark, and a replay is judged by the tap as it stands. *Tab after the system switched the tap off.* The strip is marked stale and the text unknown for 0.4 s; a Tab in that time found the field exactly as the strip was drawn for and still ended "the field changed". The pick's second look, a rest after the first, is now believed when it holds the strip's text and every letter heard since. *Arrows.* A line that ends in a space before its line break read as text to the right, and Right did nothing there. A note that ends in blank lines counted as nothing after the caret, so Right went round the strip and never reached the line below. An arrow the strip took that reached the app as well, learned only after the highlight had moved, left the strip up over a caret that had moved; the spelling bar ignored such an arrow altogether, followed the caret, and took the next Return for a pick, so a chat message was not sent. Both come down now. *The on-screen suite.* A run that was killed left more than the first clean-up looked for: test corrections under two preference keys the restore list did not name, the sentence check switched on, and on one path the sentence model moved aside. The suite now restores the whole of the app's preferences, keeps its snapshot where the next run finds it and puts the switches back first, takes out only the kinds of entry it makes itself (a fix of `teh` you kept stays), refuses to start while another run is going, and its clean-up no longer restarts the app on every run. Not done from this round: the bar's rule for a first Left, Up or Down (it still takes them), a blank read of the text after the caret, and the speed and record findings.
- **A pick types only the rest of the word (after 0.4.26).** With `g` typed and `go` picked, the strip used to delete the `g` and type `go ` again. The record of two thousand picks says nine in ten had letters already typed, two at the median, so that was two extra keys for every such letter, a word that flashed out and back, and the one place a pick sent Backspaces, which a web editor now and then loses (`wwhich`, and the repair that follows). Where the field holds the word's own first letters exactly as the word has them, only the rest and the space are typed. Letters in another case (`GE` for `Get`) or a slip the strip looked past are still replaced, and the check for a lost Backspace stays for those. *Found while moving the tests over.* Tab, Tab after such a replacing pick typed nothing for the second Tab until the app had published the first: the field was asked to read as the beginning of the new text, and `GE` is not the beginning of `Get `. The keys know every text the first pick passes through, and a read of any of them now counts as the app on its way. *Also from the sixteenth round.* Left or Up on the first word, after stepping back to it, went round to the last word, so after one Right pressed by mistake no arrow moved the caret while the strip stood. That key is the caret's again.
- **A seventeenth round: twelve agents, on the record, the code and today's two changes (after
  0.4.27).** Two of its findings were regressions in 0.4.27 itself. A pick that only adds letters
  no longer held the writer's typing, since only edits that delete asked for the hold: a letter
  pressed while the pick read the field reached the app first (`th`, Tab, `w` gave `thwat`).
  Every edit typed as keys now asks for the hold. And a Tab right after macOS switched the tap
  off believed a second read that matched the strip, though a letter typed during the outage is
  in no read for a third of a second; the second look now waits until the field has been quiet
  long enough for the keys to be given it. Also: an earlier pick's check is kept through a pick
  that only adds letters; a failed read of the text after the caret falls back to the whole
  value before it counts as "nothing follows"; Command+Delete keeps the line before it as a
  state a late app may still show; a click outside the strip arms the quiet read; and the focus
  tracker reads at once when another app comes to the front or the Space changes. The on-screen
  suite never empties the preference domain, checks its copies, puts everything back after a
  run killed within three hours, and cleans a killed run's slips only after a killed run.
  Then three more: a key still missing from the field when the next key arrives counts as a
  lower bound on how late the app is (before, only the quick keys were measured and a late app
  read as prompt); a read from the middle of a held Delete is turned away until the field
  shows what the repeats add up to or has been quiet for 0.4 s; and the training record says
  whether a pick sent Backspaces (`pickAdded`) and which tap went off (`observer`, `accept`).
- **An eighteenth round: fourteen agents set on the seventeenth round's own fixes (after
  0.4.27, before 0.4.28).** The wait for the quiet field after a tap outage lost the pick
  whenever the writer typed on within 0.4 s, which is always. It is gone: the pick's second
  look, 30 ms later, is believed again, and that one pick deletes its letters and types the
  whole word, so a letter nobody heard is left in front of the word where the check after
  every edit finds and repairs it. Only the listening tap going off counts as "keys may have
  gone unheard"; the consuming tap or an overdue hold loses no key. An outage notice no longer
  ends the check of a pick just typed. The states kept through Command+Delete are the last
  four, never an empty line or a line start, and only until the next key, so a retyped `ok`
  is not turned away for being what the line held before. The held-Delete comparison ignores
  no-break spaces and capitals. The lateness lower bound needs an app already measured and
  a read the tracker believed. The whole-value fallback is skipped after a read that timed
  out. The suite's restore fails safe: a copy back that did not come out whole keeps the
  snapshot, and no run takes a new snapshot over a kept one A Tab whose claim comes up while
  the consuming tap is off types nothing (the app has the Tab), and the monitor's later
  notice names its key, so a letter heard in between no longer voids it. Left on a first
  word reached by going round from the last steps back to the last. Keys held during an
  edit are replayed one at a time, the next only after the one before has passed the
  consuming tap and whatever it set off (a fix in place of a replayed Space, a pick on a
  replayed Tab) has gone out: as one batch the following letter reached the app ahead of the
  fix's Backspaces. The cost is about the 4 ms a key the batch took.
- **Panels go away when you stop.** Five seconds after your last key the strip and the spelling bar are taken down, and the next key brings them back.
- **Inside a word the bar waits for a pause.** A slip in the middle of a word no longer swaps the strip for a bar on every key: the strip stays (and offers the word a slip away from what you typed), and the bar comes up if you stop for a third of a second or when the word is finished.
- **Capitals like the iPhone:** the first word of a sentence and `i` / `i'm` / `i've`.
- **Words joined by a dot, slash or hyphen get the same help.** In `users.nmae`, `read/wriet` or `schema.table.colum` the word after the mark is checked and the strip completes it, and a word finished by a slash or a hyphen is checked like one before a comma (`recieve/`, `teh-`). Because such text is as often a name as prose, a fix there is offered on the bar and never made by itself, and the word after a dot is not capitalized. Web and email addresses, file names (`notes.txt`), paths (`src/main/app`, `~/Desktop`) and version numbers are left alone as before. Right after a dot the strip waits for the first letter, since a dot is nearly always the end of a sentence.
- **The second half of a hyphenated word keeps its strip (0.4.6).** While you type `user-fac` or `well-kn` the spelling check looks only at the letters after the hyphen. It used to ask about the whole token, and since no dictionary word starts with `user-fac`, the half-typed compound was a misspelling on every key: the bar that came up when you paused (`user-fat`, `well-in`) took the strip down just as you looked at it. On 80 everyday compounds that was 118 of 532 typing moments, now none. A slip after the hyphen is still caught (`well-knwon` → well-known), and the finished compound is checked whole as before. A word typed straight after a long dash (`done—then`, which macOS writes for two hyphens) gets a strip as well; it used to get none.
- **A key the app shows before Cotabby hears it is still checked (0.4.7).** Now and then a text field reports a typed character a few milliseconds before the key itself reaches Cotabby. Cotabby then waited for the field to change, which it already had, gave up after 400 ms, and never checked the word that key finished: `teh ` stayed, or a sentence start kept its small letter. It only recognized the case when the spelling check had looked at the letter just before, which it rarely has in a word typed in one go. The word strip follows every key, so it is now the one asked whether the field is already a key ahead. Measured on the on-screen suite: 1 of 1,371 keys ran into this on 0.4.6.
- **A busy app in front no longer slows the strip or takes Tab from it (0.4.7).** Every read of the text field is a request to the app in front, made on the same thread that handles your keys, and a chat app that is drawing a long reply takes 30 to 300 ms to answer one. Cotabby read again every 10 to 30 ms, so in such an app that thread did little but wait: against a test app answering in about 100 ms, the strip came up to 700 ms after its key, Tab picked the word 6 times in 12, reached the app twice and did nothing four times, and macOS switched Cotabby's key tap off 7 times for answering too slowly. Four changes: after a slow read the field is left unread for twice as long (`FieldReadPacing`, fast apps are read as before); a key is handled once by whichever of the two taps gets it first, and whether a panel takes it is decided at that moment (a queued key used to reach the consuming tap before the listening one, and Tab then went to the app); a read that catches the caret from before the last key is recognized, where it used to look like a caret inside a word and took the strip down; and a pick waits 1.2 s for a slow app before giving up, not 0.5. Same test afterwards: 12 of 12 picked in two runs, none to the app, none dropped, 9 strips in 10 within 260 to 350 ms. `E2E_ONLY=busy Tools/e2e/live-smoke.sh` repeats it.
- **In a slow app a slip is fixed from your keys, not from the app's report of them (0.4.7).** An automatic fix used to wait until the text field read the finished word. A busy chat app takes 150 to 400 ms to show a key, or does not show it before the wait gives up, so the fix came late, landed on the next word, or never came: the spelling check stopped working because another app was slow. A fix is backspaces and a word, typed as keys after your own, so the app applies it to what you typed whether it has reported that yet or not. When an app has been showing keys late (60 ms or more, smoothed over its last few keys, `HostLateness`) or answering reads slowly, the fix is typed one run-loop turn after the space, provided the strip's record of the keys (`TextFromKeys`) vouches for the text. The app's late report of the unfixed word is then recognized and not fixed a second time (`AutoFixOutcomeTracker.isAwaitingFix`). In an app that shows keys promptly nothing changes: the fix still waits for the read, which is also where a host's own autocorrect would be seen. Spelling bars still wait for the read.
- **A pick that lost a Backspace is put right, and a closing bracket goes against the picked word (0.4.8).** A pick presses Backspace once per letter typed and then types the word. In a week of recorded typing, 4 of 17 picks in a native notes app left a typed letter in front of the word (`ph` picked as `physical` read `pphysical`), against none in 600 in a chat app: the app had not acted on one Backspace. The cause is on the app's side and cannot be seen from outside, but the result can: the first read after a pick, with no key pressed since, shows the writer's first letters followed by the whole picked word. No correct pick and no in-between state reads like that, so the leftover letters and the word are deleted and the word is typed once more (`PickLeftover`, tried once per pick). Separately, a word picked inside parentheses was closed as `(the word )`: the rule that moves a full stop or comma in front of the space a pick adds now covers `)`, `]` and `}`.
- **Every popup is the same see-through frosted glass (0.4.18).** Only the word strip was frosted in 0.4.17, and the spelling bar beside it still had the light Liquid Glass look with a bright white key, so the two read as different apps. The frosted glass now lives in the shared chrome (`PopupFrost` in `PopupChrome.swift`) and every popup uses it: the word strip, the spelling bar, the fix choices, the sentence cards, the emoji picker, the macro preview and the My Words offer. Always dark, the system's behind-window blur on every macOS version, a fine grain, and on Clear glass a quarter of the old veil (`PanelGlass.frostedVeilShare`: 12 to 14 percent black), so more of the page shows through. Every selected slot is the same light gray frost (`PopupSelectionChip`), with light text on it.
- **More see-through glass (0.4.19).** On a real screen 0.4.18 still read as a dark card: most of the dark came from the system's frosted material, not the veil over it. Clear glass now lays no veil and draws the material at 0.65 strength (`PanelGlass.frostedMaterialOpacity`, set as the effect view's `alphaValue`), so the rest of the page comes through unfrosted. Picked from a side-by-side of 1, 0.8, 0.65 and 0.5 over light and dark pages; at 0.5 the slab turns light gray on a white page and the text behind competes with the words. Standard and Solid are unchanged. `MyWordsRenderingTests` also writes each popup alone over white and black with the blur hidden, to lay over pictures of pages.
- **Glass toned back to 85 percent frost (0.4.20).** On a real white page 0.4.19 looked bad: the unfrosted share shows the page's text sharp, and dark glass over white turns a muddy gray. Clear now draws the material at 0.85, half the unfrosted share of 0.4.19, still with no veil.
- **Back to the 0.4.17 glass, on every popup (0.4.21).** The see-through rounds (a quarter veil in 0.4.18, the material drawn at 0.65 and 0.85 in 0.4.19 and 0.4.20) were annoying on a real screen: over a white page the slab went muddy gray and the page's text showed through the words. Clear glass is back to the density the writer approved in 0.4.17, full frost with half the veil (`PanelGlass.frostedVeilShare` 0.5, 24 to 28 percent black), and `frostedMaterialOpacity` is gone. The continuity from 0.4.18 stays: every popup uses this one glass.
- **The word strip is translucent frosted glass, and the word Tab types is under a light gray frost (0.4.17).** 0.4.16 stacked the strip's own black tint (28 to 40 percent) on the glass's smoke (48 to 56), which hid the page; glass has to show what is behind it. The strip now uses the system's behind-window blur (the HUD material) on every macOS version (`PopupHUDChrome.frosted`), which frosts the page into soft shapes instead of the light blur of Liquid Glass's clear variant that left text behind it sharp enough to compete with the words. On it the glass's smoke is drawn at half strength (`CandidateListView.wordStripVeilScale`: 24 to 28 percent black, the strength measured for that material on macOS 14 and 15) and the strip's own frost is a thin wash with a fine grain. The word Tab types sits under a light gray frost with a lit top edge (`SelectedFrost`), not a darker pocket, which was too subtle to tell apart; the `tab` keycap matches.
- **The word strip is black tinted frosted glass (0.4.16).** The whole strip now carries its own etched layer over the panel's glass (`TintedFrost`: a dark smoke that deepens toward the base and a fine grain), and the word Tab types sits in a slightly darker pocket of it (`SelectedFrost`), not under a lighter pane: a bright patch was what kept drawing the eye. The pocket's corners are the strip's radius less the gap between them, so the two curves run parallel. The `tab` keycap is dark glass with a faint rim.
- **The word strip is smoked glass, and the word Tab types is frosted (0.4.15).** The strip is on screen nearly all the time and should sit in the background of the page, so it is now always dark smoked glass whatever the system appearance (`CandidateListPanelController.wordStripAppearance`); the spelling bar and the sentence cards, which ask for a decision, still follow the system. The word Tab types is marked with no color at all: a pane of frosted glass over it (a milky haze, a fine grain, a lit top edge, a soft shadow; replaced in 0.4.16) and a frosted `tab` keycap, and the other words are a step quieter. The accent ring of 0.4.13 and a navy glow tried in between both pulled the eye to the strip on every word. Also: after an underscore the strip completes the next word as after a hyphen (`my_na` → `name`); only for the strip, so the spelling engine still leaves `snake_case` identifiers whole (`CurrentWordExtractor.stripJoiningMarks`).
- **Four fixes from a review of 0.4.12 (0.4.14).** (1) `wont`, `whats`, `heres`, `wheres` and `whys` are never offered back as typed words: the web-counted spelling dictionary lists them (`wont` 3.9 million times), and offered back `wont` led the strip with the Tab key on it where the near miss `won't` had been offered (`NextWordPredictor.contractionsWithoutApostrophe`). (2) A word typed in full is shown exactly as typed, so a text that uses `Will` as a name no longer turns a pick of `will` into `Will`, and the pick types only the space. (3) Word joiners are line breaks only in Teams; in other apps they are read as spaces, because web editors put them inside sentences as anchors and a line break there made the next word a sentence start. (4) A word on My Words that no dictionary has (`kubectl`) is offered by the strip from the list itself, not only after it has appeared twice in the field, and typed in full it is offered back. Picking the word already typed now types only the space instead of deleting the word and typing it again.
- **The word Tab types is marked as focused (0.4.13).** The strip marked the word Tab would type with a light chip and a nine-point arrow, close enough to the other words that the writer could not be sure Tab was the strip's, and a Tab that went to the app instead moved focus or sent the message. That word now has an accent-colored ring (the way macOS marks keyboard focus) and a `tab` keycap. The mark follows exactly the rule that decides whether Tab picks: where Tab stays the app's (single-line fields such as a search box or a subject line, and code editors), no word is ringed and every word shows its Option chord, so the strip says plainly that Tab is not for it.
- **The word you typed is in the strip, in the tense you typed it (0.4.12).** The strip used to leave out the letters typed whenever they already made a word: typing `need` showed `needed` and `needs` but never `need`, so the right spelling never appeared and the form offered first read as the wrong tense. In a recorded fortnight a whole typed word was in the strip 0% of the 8,800 times it happened. Now the letters typed are offered back when the spelling dictionary, the word list beside it or the writer's own learned words have them (never from the n-gram table, which was counted from web text full of misspellings), ranked by the model with its other forms. It leads when it is twice as likely as the best longer word (`LanguageModelMix.typedWordShare`): on the tuning passages, typed in full the word is first 95.6% of the time and ahead of its other forms 97.7%, while the first suggestion during a longer word is right 66.9% of the time against 67.4% before.
- **Teams messages with several lines are read as lines (0.4.12).** Teams hands Accessibility a message with an invisible word joiner (U+2060) wherever a new line, paragraph or quoted reply starts, not a line break. Cotabby read the last word of one line and the first of the next as one word: no strip for the first word of every new line, and the words before the caret ran on from the line above. Field text now has those characters (and byte-order marks and zero-width spaces) turned into the breaks they stand for as it is read, one character for one, so every position still points at the same place in the field (`InvisibleTextBreaks`).
- **My Words (0.4.12).** A word list the writer keeps, named to the word model in one line before everything it reads (`My words: necessary, rhythm.`), so those words come up sooner. After the writer corrects the same word three times (retyping it, changing or undoing an automatic fix, or picking it from the spelling bar), a small prompt in the top right corner offers to add it; it never takes the keyboard, goes away by itself after 15 seconds, and is kept out of screen sharing. Settings → Writing → My Words lists the words, with Add and Remove. The line is never cut from a long document and changes only when the list does, so the model's memory of having read it stays valid and it costs no time per key. Measured with `LM_WORDS`: thirty long, often-misspelled words named this way were first in the strip 74.0% of the times they were typed against 67.2%, and every other word was first as often as before.
- **The strip draws at the key again, and never re-orders itself (0.4.11).** 0.4.9 made the strip wait for the model's exact pass on every letter, judged on a Mac where a pass takes 11 ms. A recorded week on a Mac where a pass takes 34 to 43 ms showed the cost: the strip came a median 52 ms after its key, from 12 ms on 0.4.8, because the wait usually ran into its 50 ms limit. It did halve the words whose first suggestion changed with no key (16% of words to 8%). Measured on the test documents, what the wait buys is the first word right 69.0% of the time against 68.8% when the strip is drawn from what the model had at the key (`AT_KEY=1` in the harness). So the exact pass is now never waited for and never redraws a strip: its numbers replace the ones in hand silently and the next key's strip is drawn from them (`WordLanguageModelService.acceptRefinement`). That removes the wait and the re-order both. Two changes for the other half of the swaps, the ones before any letter, where the table's order is shown first and the model's replaces it: the look-ahead that prepares the next word's answer now runs before the exact pass instead of after it, and the longest the strip holds for a word's first answer follows the model's speed on this Mac (`LanguageModelWait`: twice a typical pass plus 15 ms, between 50 and 120 ms; 85 ms where a pass takes 35).
- **The strip and the spelling bar stay out of a shared screen (0.4.10).** In a meeting with the screen shared, a spelling bar over a message shows everyone the slip and the fixes offered for it. Every Cotabby panel (word strip, spelling bar, ghost text, emoji picker, field indicator) now has its window's sharing type set to `none`: the window server draws it on the writer's own display and leaves it out of the frames it hands to screen sharing, recording and screenshots. That is the flag meeting overlays use to hide themselves (Electron's `setContentProtection` sets the same one), and it costs nothing: no process, no capture, nothing stored. One object owns it (`ScreenSharePrivacy`); each panel is handed to it once. Apple documents no API that guarantees a window stays out of a capture, and reports differ on which macOS versions honour the flag for ScreenCaptureKit, so the app tests it where it runs: Settings → Appearance → Check Now puts up two small squares, one hidden and one ordinary, takes a ScreenCaptureKit capture of them and says which it found (`ScreenShareVisibilityCheck`; needs Screen Recording). On macOS 26.5 the hidden square was not in the capture. On by default; turn it off (same pane) to take a screenshot that shows the strip. A camera pointed at the screen is not covered.
- **The strip's exact order costs one pass of the model, and the strip waits for it (0.4.9).** One pass of Gemma 4 E2B over a single piece takes about 10 ms on the GPU, and no llama.cpp setting changes that (flash attention on or off, thread count, context size and the CPU were all measured; the CPU is seven times slower). What could change is how many passes a word needs. The exact numbers for the words the typed letters single out took one pass per first piece, up to three in a row. They are now read in one pass: each piece goes in at the same position on a sequence of its own that shares the text (`LlamaTokenModel.scoresAfterEach`), which costs what one piece did. On the test documents the suggestions are identical and nine in ten exact passes finish within 15.9 ms, where it was 21.5. And the strip is no longer drawn from the first estimate and drawn again when the exact numbers land: it waits for them (`isAnswerPending` now covers the exact pass), up to the same 50 ms limit as before. A recorded day had the first word of a strip change without a key 694 times.
- **Fewer things that flicker (0.4.9).** Found by reading every path that shows or hides the strip and the bar. A key held down (Delete through a line) is no longer followed repeat by repeat: the strip comes down, and the field is read once when the key is let go; it used to redraw thirty times a second. The spelling bar for an unfinished word is not put up when the strip already lists the same fix: the two used to swap at every pause and swap back at the next letter. A strip held back for the model is dropped by Return, Escape, an arrow or a shortcut; it used to come up a moment later over a message that had just been sent. A fix is not typed while Command, Control or Option is held, because macOS adds held modifiers to posted keys and a Backspace then deletes a word or a line. And the opt-in training record writes its file on a background queue: it used to open, extend and close the file on the typing thread for every word.
- **A read the app does not answer is not a field that is gone (0.4.7).** Cotabby gives the app in front 50 ms to answer each read of its text field. A chat app that is busy for a moment misses that now and then, and the read came back empty, exactly like the read of a field that has lost focus. It was taken as that: the strip came down while the writer was looking at it, the text the keys had left was forgotten, and Tab pressed in that moment went to the app (reported in a chat app, where it moved the focus to the next button). `AXHelper` now counts the reads an app left unanswered, and `FocusTracker` does not believe a capture that found no field when one of its reads went unanswered, the same app is still in front, and the field was seen within the last 1.2 s (`UnansweredReadGrace`). An answer that the field is gone, or another app in front, is believed at once. `Tools/e2e/live-smoke.sh` has the case (`stall_cases`, with the test app's new `stall <ms> <every ms>`), and the training record counts how often it happened per word (`lag.missed`).
- **One job by default, and far less memory (0.4.7).** The defaults are now spelling fixes and the word strip, and nothing else. With the strip on, ghost text is never generated, but its model was still loaded: in the running app it was 5.0 GB of the 9.2 GB of model files mapped, next to the strip's own 3.6 GB model and the 0.6 GB sentence model. The ghost-text model is no longer loaded or warmed up while the strip is on, and comes back when the strip is switched off. The screenshot and text-recognition pass taken for every focused field, which only ever fed a ghost-text prompt, is skipped too. The second look at finished sentences is off unless turned on (Settings → Writing → Check Finished Sentences, which used to switch only the endpoint's proofreading and now switches the local pass as well), and its model stays on disk while it is off. The small icon at the edge of the field is off (Settings → Appearance → Show Field Indicator). An install from before 0.4.7 is switched to these defaults once, on its first start; after that the switches are the writer's. Measured on the running app afterwards: 3.6 GB of model files mapped (the strip's model) and the 46 MB word table, 311 MB of its own memory where it was 853 MB.
- **A slip you fix two ways is asked about, and one rejection does not undo a long habit (0.4.7).** A fix you have made twenty times or more loses half its count when you undo or replace it once, where it used to drop to two; three in a row still take it down. A fix is only made for you while you have made it at least four times for every time you chose your other word for the same slip. And a slip you have corrected to two different words, with neither a habit, shows both as a choice and types neither. On a recorded day a short slip the writer makes for two common words lost a habit of over fifty uses to one replacement, and for the next hours the dictionary's word was typed for them 8 times, with 19 bars and 4 retypes before the habit was back.
- **Sentence pass** (off unless turned on, from 0.4.7) when you finish a sentence (`.` `!` `?`), and in a line with no closing mark whenever you stop typing in it (from five words, 0.7 s after your last key, at the end of a word). An unfinished line's last word is left for the next look, since what follows often decides it; a fix you undo and a word you typed past on the card are not brought up again in that line:
  - fixed automatically: doubled words (`the the`), `hello ,world`, double spaces, leftover certain typos;
  - also fixed automatically: `could of` → could have (not `of course`);
  - reviewed in one pass: likely wrong words judged from both sides (`went their yesterday` → there, `to tired` → too, `I want to by a car` → buy) and uncertain typos. The card steps through them: Tab takes the fix and moves on, ←/→ pick another option, Esc keeps your word (and it is not flagged there again). Typing closes it with no change. Wrong words are never changed without asking.
- **Learns you:** a fix you pick or retype ranks higher next time. Once you have made the same fix for the same slip twice, that word leads the bar whatever the dictionary thinks is likelier, and from the third time it is made for you (`wich` → which, for someone who always means *which*, even though *with* is the commoner word). A slip you correct to two different words about as often has no habit and stays a choice. Undoing a fix marks the word as meant; correcting it yourself later takes that back. A fix only counts as undone once it has been seen in the field and is gone again, so a fix that never landed is not read as you rejecting it.
- **Learns the words you keep.** A word Cotabby flags that is still there, as you typed it, in three lines you finished or sent becomes yours: no more bar, the strip offers it, and the sentence pass leaves it alone. A word you have ever corrected is never learned this way, and correcting a learned word once takes it back out.
- **Knows software terms:** about 1,130 engineering words are built in, so `backend`, `kubectl` and `jsonb` are not flagged, slips go to the term (`frontned` → frontend), and the strip offers `Kubernetes`, `JSON` or `repo` where the text calls for them (see "Software-engineering vocabulary").
- **Learns your working vocabulary** (Settings → Writing → Learn From My Sentences, on by default). Three things, all on this Mac:
  - every word of a sentence you finish is counted, with the words before it. A sentence with a system name or a term in it used to teach nothing; now only the unknown spelling itself is left out, so a slip is never offered back;
  - the strip's order then leans toward the words you use far more than general English does (`replay`, `tenant`, `backfill` for someone who writes them all day) and toward what you wrote after the same words before, without overruling the model where it is sure;
  - the word model reads your last few finished sentences before the field you are typing in, so in a chat box it starts a new message already knowing the subject, the terms and the names of the last ones. Those sentences are kept in memory only, about a page, and are gone when Cotabby quits.

  On a day of real work sentences this took the first suggestion from right 44% of the time after one typed letter to 54%, and from 54% to 65% after two (see "Learning the writer"). "Clear Learned Words, Phrases and Fixes" clears all three, and with them the fixes you accepted and the words you kept as typed. Nothing new is learned while Show Next-Word Predictions is off.
- **Learns your words:** a name or term the dictionary lacks, once you have written it twice, becomes a correction target in your capitals (`lindqvsit` → Lindqvist instead of Lundqvist). Stored locally; "Clear Learned Words, Phrases and Fixes" clears it.

## Training data (opt-in)

Settings → Writing → **Training Data** has a switch, **Save Training Examples**, that is off until you
turn it on. With it on, each sentence you finish is saved with everything Cotabby did while you wrote
it, so a model can be trained on your own writing and the places Cotabby got wrong can be found.
**Export…** writes one JSON object per line (wrapped and cut down here for reading; in the file the
keys are sorted):

```json
{"scope":"sentence","day":"2026-11-17","app":"com.apple.Notes","context":"We left early.",
 "typed":"I drive a Tyoda to wrok evry day.","final":"I drive a Toyota to wrok every day.",
 "accepted":[{"typed":"evry","fix":"every","how":"autoFix"},{"typed":"Tyoda","fix":"Toyota","how":"sentenceFix"}],
 "rejected":[],
 "session":{"version":"0.4.0","stripModel":"gemma-4-E2B.i1-Q6_K.gguf","hasSentenceModel":true},
 "steps":[
  {"kind":"strip","ms":0,"before":"I","word":"drive","shownFirst":["have","am","was"],"shownLast":["drive","drove","dropped"],"lettersTyped":2,"rank":0},
  {"kind":"decision","ms":4100,"before":"I drive a Tyoda to wrok","word":"evry","how":"fixed","candidates":["every","very"],"scores":[1.6,0.7],"confidence":0.97},
  {"kind":"outcome","ms":4900,"word":"evry","final":"every","how":"autoFixKept"},
  {"kind":"sentencePass","ms":6200,"before":"I drive a Tyoda to wrok every day.",
   "changes":[{"typed":"Tyoda","written":"Toyota","probability":0.97,"action":"fixed"},{"typed":"wrok","written":"work","probability":0.41,"action":"left"}]},
  {"kind":"sentenceFix","ms":7400,"how":"kept","final":"I drive a Toyota to wrok every day."}]}
```

The first block is the training pair:

- `typed` is the sentence as you first typed it (the model's input) and `final` what you ended up with
  (its target). A sentence nothing was done to has the two equal, which teaches a model what to leave alone.
- `accepted` lists changes you kept: `autoFix` (fixed for you, you typed on), `picked` (chosen from the
  bar or card), `selfCorrected` (you retyped it), `sentenceFix` (fixed when the sentence was finished).
- `rejected` lists what you turned down: an `autoFix` or `sentenceFix` you undid, or a fix that was
  `offered` and you kept your word. These are the "do not change this" examples.
- `context` is up to 300 characters of what stood before the sentence, `app` the app it was typed in
  (its bundle identifier), and `session` the build and models that were running.

`steps` is what happened on the way, in order, with `ms` counted from the sentence's first step. It
is there because outcomes cannot be read backwards: "`evry` became `every`" does not say what was
offered, how sure the engine was, or what you typed past.

| `kind` | Written when | What it holds |
|---|---|---|
| `strip` | you finish a word, or pick one | the slowest moments while the word was typed, in milliseconds (`lag`: `key`, a key waiting before Cotabby heard it; `strip`, a strip appearing after its key; `read`, one read of the text field; `model`, one pass of the strip's language model; and one count, `missed`: reads the app left unanswered); every strip drawn for the word with the letters typed at the time (`draws`), `listedAt` and `listedSlot`: how many letters you had typed when the word you meant first stood in the strip, and where; also the strip before any letter (`shownFirst`) and as it last stood (`shownLast`), how many letters you had typed by then, the slot you picked (`pickedSlot`, absent when you typed the word out), and `rank`: where the word you meant stood in the last list (0 is first, absent when it was not listed); from 0.4.30, `preview`: the word the two-word preview would have shown after this one, with `share` (how sure the tables were, 0 to 1), `own` (how often you typed it right after this word) and `spread` (in how many texts you used it). Nothing shows it yet: this is its silent trial |
| `decision` | the spelling engine flags a word | what it did (`fixed` without asking, `offered`, `offeredChoices`, `offeredWrongWord`, or `held`), its candidates best first with their scores, and the trained model's `confidence` in the first one. From 0.4.22 also where your own history stood for the slip (`habit`: `settled`, `lifetime`, `leads` or `split`, with `uses` and `rival`, how often you made your first and second fix for it) and `midWord` when the word was still being typed |
| `edit` (0.4.22) | a word Cotabby typed has been checked against the field | `what` was typed (`pick`, `pickFromKeys`, `fix`, `repair`, and from 0.4.31 `bar`, a spelling-bar pick) and `how` it ended: `landed`, `notLanded` (0.4.31: the field still held the word as it was before the edit, so the app never applied it), `repaired` (letters were left in front of the word and it was typed again), `leftover` (the same, not repaired), `other` (the field held something else) or `unverified` (no read could say); `left`, the characters left standing; `keys`, what you had typed since; `after`, milliseconds from the edit to the read |
| `pickMiss` (0.4.22) | you picked a word and nothing was typed | why, in `how`: `fieldChanged`, `wordGone`, `hostNeverCaughtUp`, `caretInsideWord`, `editInFlight`, `keyFollowed`, `keyReachedTheApp` (0.4.23), `uncountable`, `notTyped`, and from 0.4.23 `wordFinished` (Tab came after the word's space, before the strip for the next word was drawn); from the spelling bar (`what` `bar`): `wordChanged`, and from 0.4.23 `notTyped` and `keyFollowed` |
| `offerCameBack` (0.4.33) | the review card brought back offers you had typed past | `keys`, how many words it asked about; what you chose is recorded as any choice on the card |
| `fixRoute` (0.4.23) | a fix was typed | by which route: `atKey` (your Space was kept from the app and the fix typed in its place), `fromKeys` (from your keys, after the Space had gone to the app) or `afterRead` (once the app had reported the word) |
| `pickTop` (0.4.23) | Tab typed the first word for letters typed since the strip on screen was drawn | `lettersSince`, and the word typed |
| `fixMiss` (0.4.22) | a fix was decided and not typed | why: `targetChanged` (the field no longer held the word), `writerTypedOn` (you had typed keys the field did not show yet), `notTyped` |
| `noStrip` (0.4.31) | a word is finished and no strip was drawn for any of its letters | `how`: the last reason the strip was taken down or not drawn, in the debug log's fixed words (`nothing to predict for this text`, `a click outside it`, ...), or `never drawn`; never the word |
| `myWords` (0.4.22) | the My Words card, and from 0.4.31 the strip's right-click menu (a listed address is written as its outline, `a.a@a.a`) | `offered`, `added` or `declined`, and the word; from the menu `neverSuggest` or `alwaysSuggest`, with no word |
| `tap` (0.4.22) | macOS switched a keyboard tap off | `timeout` (Cotabby was too slow over a key) or `userInput`; keys pass Cotabby by until the tap is back on. From 0.4.23 also `holdOverdue`: the hold on typing during one of Cotabby's edits ran its full 1.5 s |
| `outcome` | you react | what became of the word: `autoFixKept`, `autoFixUndone`, `autoFixReplaced` (you changed the fix into a third word: a wrong fix, with the word you meant), `picked`, `keptAsTyped`, `selfCorrected` |
| `sentencePass` | the sentence model has read the finished sentence | every word it would change, its probability for it, and whether that was enough to fix it (`fixed`), to ask (`asked`), or neither (`left`) |
| `sentenceFix` | you type on, or undo | `kept` or `undone`, and the fixed sentence |

So a word the strip never had (`rank` absent, many `lettersTyped`), a fix made unasked that you undid
(`decision` `fixed` then `outcome` `autoFixUndone`), a right fix the engine was too unsure to make
(`confidence` under the bar, then `selfCorrected`), and a misspelling the sentence model saw and left
(`action` `left`) are each one line to find. `Tools/training/summarize.py <export>` counts them: how
often the word you meant was first in the strip, which fixes you undid, and what the sentence model saw
and left.

A fix whose sentence was never saved (a line you did not finish, or one too short or too long to keep)
is exported with `scope` `word`; its `steps` carry the engine's decision and what the strip showed, so
it still says where in the line it happened. Other steps that fit no saved sentence are exported with
`scope` `strip`, `decision`, `sentencePass` or `note` (the kinds added in 0.4.22 when they fit no sentence; a `tap`
step always stands alone).

The 0.4.22 kinds exist because the record said what was decided and what you ended up with, and
nothing about what happened in between: "a fix was made" did not say whether its keys landed, "no
pick" did not tell a word you typed out from a Tab that came to nothing, and why the same slip was
fixed one hour and offered the next was nowhere. Each is now one step, written when it happens, with
no more text than the steps around it hold and no time of day. `Tools/training/summarize.py` prints
them: edits by kind and how they ended (and in which app letters were left), picks that typed
nothing by reason, fixes not typed, and how often a slip you had fixed before was fixed for you, by
where your history stood.

The first export from a work day on 0.3.1 had 187 of 417 fixes without a sentence. Three causes were
found and fixed in 0.4.0: a chat line that ends in a full stop and is sent with Return was never saved
(only lines without one were), a sentence sent within 0.8 s of its full stop was dropped because the
field was already empty, and a fix was looked for in its sentence by exact capitals (`the` was not found
in `The cat`).

The first full day recorded on 0.4.3 (1,043 records) showed what the record itself was missing, and
0.4.4 fills it in:

- **Every line of a message.** Only the last line was saved when Return sent a message; a line ended
  with Shift+Return is now saved like one that was sent. About 72% of the lines typed that day were
  saved.
- **The whole last word.** A line was saved as the app had last reported it, so one line in ten ended
  in a word cut short (`gy` for `gym`). It is now saved as the keys left it.
- **The two-word preview's silent trial** (`preview`, from 0.4.30). A dim second word after the word Tab types would let one Tab type two words. Shown when it is wrong, it is one more thing to read and to ignore, so it is measured before it is shown: after each word you finish, the record holds the word the preview would have offered, worked out from the word table and your own counts only (never the language model, which answers for one text at a time). `Tools/training/summarize.py` judges each against the word you typed next and prints how often it was right at each least share and own count, so the bar for showing it comes from your typing, aiming at about 8 in 10 right.
- **How quick it was** (`lag`, from 0.4.7). A day's record said what the strip showed and nothing about when, so "it felt slow today" could not be checked against it. Each word now carries four durations (no time of day): how long its slowest key waited before Cotabby heard it, how long its slowest strip took, how long the slowest read of the field took, and how long the slowest pass of the strip's language model took. Next to them is one count, `missed`: how many reads the app in front did not answer within 50 ms while the word was typed. Before 0.4.7 each of those took the strip down. The session line also says how much memory the Mac has (`memoryGB`), since a 3.8 GB model is a different thing on 16 GB than on 64. `Tools/training/summarize.py` prints their spread. Reads of 30 ms or more are the sign of a busy app in front.
- **What the strip showed at every letter** (`draws`, `listedAt`, `listedSlot`). `rank` only looked at
  the last strip, which is usually drawn for the complete word and so never lists it: `rank` was
  absent for 720 of 840 typed-out words, and for 466 of those only for that reason. And nine words in
  ten had no strip step at all, because the strip for the next word was drawn before the finished one
  was reported.
- **Wrong fixes you replace** (`autoFixReplaced`). A fix you delete and replace with another word left
  no trace: 8 of 10 wrong fixes that day were invisible to the record and to the count that tunes the
  auto-fix threshold.
- **When and where, on every record.** `day` and `app` are stamped on every line, and each example has
  `run` (a random name for one launch of the app) and `at` (milliseconds into that launch), so the
  single events whose sentence was never saved still line up in time. They had neither.
- A sentence that ends in several marks (`!!!`) is saved, a dot inside a file name no longer cuts the
  sentence there, a sentence's `context` is read when the sentence is finished and not 0.8 s later when
  a sent message's field is already empty, and a sentence-model pass over a line that was still being
  written is a step of the sentence it became.
- A `decision` step is now written when a bar is really shown or a fix made. Before, one was written
  on every key while a word with a slip in it was being typed (1,173 of 1,886 that day), which read
  as 1,400 offers where there were 280.

Not recorded: a change you make to a sentence by going back to it after typing on (only what you do
at the caret as you write is seen), and letters you typed and deleted inside a word.

This is a training record, not a keystroke log, and the code is written to keep it that way
(`Services/Spelling/TrainingLog.swift`):

- Nothing is saved until the switch is on.
- Sentences, words and what Cotabby did with them: no key presses or shortcuts, no window titles,
  nothing from a field once it is deleted before a word is finished.
- Order and pace, not the clock: times are milliseconds since the app's first line of that launch,
  and a sentence has a calendar date but no time of day.
- Two things have a switch of their own under the main one, on by default: **Include the Text Before
  Each Sentence** and **Include the App**. Turn them off to keep sentences only.
- Only where Cotabby is working: never password fields, nothing while Cotabby is off, paused, or
  disabled for the app in front. Sentences with a web address (with or without `https://`), an email
  address, or code are skipped with everything recorded for their words. Fragments under three words
  and blocks over 400 characters are not saved as sentences; what Cotabby did with a word in them
  (a fix, a pick, the strip shown) still is.
- One file on this Mac, readable only by your user (`~/Library/Application Support/Cotabby/training-log.jsonl`),
  never uploaded. It leaves the Mac only through Export, to a place you pick.
- **Show in Finder** and **Delete All** are next to the switch. The file is capped at 100 MB (the older
  half is dropped past that); a word typed with the strip on is about 200 bytes.

A file written by 0.3.1 or earlier still exports; its sentences have the training pair and no `steps`.

### The performance profile

Kept from 0.4.39 whether or not Save Training Examples is on, in a file of its own
(`~/Library/Application Support/Cotabby/inference-profile.jsonl`), and written into the same Export after
the examples, as lines with `"scope":"inference"`. **It never holds anything you typed or a model
wrote**, not a word, and not which app you typed in: numbers, fixed words, and the names of model files
and of the apps using the Mac most. It is readable only by your user, never uploaded, capped at 40 MB,
about a week of heavy typing (the older half then goes), and Delete All removes it.

| `event` | One for | What it says |
|---|---|---|
| `pass` | every run of a model | which feature and model, and for what (`answer`, `lookAhead`, `refinement`, `refineAndLookAhead` for both in one run, `wake`, `correct`, `generate`, `prefill`, `ocr`, `load`, `warmUp`); how long it waited its turn, ran, and took to its first token; that time split into CPU (`submit`), GPU (`gpuWait`), our own arithmetic (`scoring`) and waiting for the main thread (`handOver`); pieces read, reused and written; what became of it (`fate`: `late` is work nobody read) and what was `dropped` before it ran; CPU time, share on the fast cores, time spent waiting for a core, pages read back from disk, energy, how long the model had rested, and which other model ran at the same time |
| `word` | every word finished with the strip on | the slowest key, strip, read, model pass, spelling decision and choice of words while it was typed, and how long the app had shown nothing new (`frozen`); `slow` names those of a tenth of a second or more; how many letters it took for the word to stand in the strip, and the slot picked |
| `trouble` | everything that went wrong | a pick that typed nothing, a fix that did not land, a Tab that went to the app, a word with no strip, a keyboard tap switched off, or a feedback note you saved, with the fixed reason |
| `machine` | once a second while models run, and after a slow run | CPU (fast and slow cores apart), GPU, memory free and pressure, swapping, heat, low power mode, battery, Cotabby's own share |
| `apps` | every ten seconds while models run, and after anything slow or wrong | the heaviest apps by processor, memory and GPU, a browser's helpers counted as the browser; and what the system's own processes used, by name when that was over a core |
| `launch`, `model` | each launch and each model loaded | the build, the chip and its cores, the memory; the model's size, layers and quantization |

`run` and `at` are the same clock as the training record's (`at` there plus its session's `startedAt`), so
with both on, a slow word can be named. The apps list is what another app *used*, read from the
system's counters; no window, title or document is looked at.

```bash
python3 Tools/training/read_profile.py <export.jsonl>
```

prints each model's runs and where their time went, how much of the strip model's work was of use, what
slow runs have that quick ones do not, the words that were slow and by what, and the worst moments one
by one with the Mac and the apps at that moment. Start there when something felt slow.

What it costs: about 5 microseconds a run on an M3 Max, on the thread that ran the model
(`InferenceProfilerTests` prints it); reading the Mac and writing the file happen on a queue of their own.
A run nobody recorded would be a hole nobody sees, so the tests count the lines of the real services on
a real, tiny model, and `Tools/training/check_profile_coverage.py` (part of `Tools/check.sh`) fails when
the source has a way to run a model that the profile does not hear of. Not in it: the cloud endpoint,
which does not run on this Mac, and what Apple Intelligence does inside its own process, of which only
the times are known.

**Checking a build against your own writing.** `cotabby-spell --replay <export>` types an export
again through the current engine (see "Testing"). On the first real export (187 sentences and 184
fixes without a sentence, one work day), 0.4.0 fixes 61% of the slips in sentences without asking on
a fresh install and has the right word made or first on the bar for 79%; replayed in order with what
the app learns along the way, 69% and 85%, with 1.4% changed to another word. Of 1,877 words that
were left as typed it changes 30 without asking, 29 of them slips that had been left in the text.
That replay is also what found the three learning faults fixed in 0.4.0 (see "Learns you" and the
sentence model's limits).

The examples are joined from small events at export time (`Support/Spelling/TrainingExamples.swift`),
because the events for one sentence do not arrive in order: a sentence fix is confirmed only when you
type on, and an undo replaces a sentence that was already saved.

## Engine

- 82k-word dictionary with SymSpell (edit distance 2), preloaded in memory at launch, plus the common American and current words it lacks (see "American spelling and current words").
- Sound-alike index over the 30k most common words (`skool` → school, `fisical` → physical), including words whose sound is one slip off once the word is finished (`apsolootly` → absolutely, `comfterbul` → comfortable).
- A table of ~340 certain misspellings and dropped apostrophes (non-words only, no slang).
- 242k English word pairs for context (`know wich` → which, `different form` → from).
- A context table of word sequences up to four words long (48 MB, memory-mapped), counted from 114 million words: Tatoeba sentences, news, web pages, Wikipedia, and film subtitles. It feeds the next-word strip and tells the two models below how well a candidate fits the words around it. See "Context table" below.
- A gradient-boosted tree model (250 small trees, 184 KB, about 5 µs per candidate) reorders the candidates for a finished word and gives the probability that the first one is what you meant.
- A second tree model (300 trees, 444 KB) judges every correctly spelled word against words one slip away or sounding the same, using the words on both sides in a finished sentence and the words before it at the caret.
- Optional: Jev (TypeSafe) can re-rank unsure words from the full sentence; Groq can add a grammar check. Both off unless you add a key.

Measured with `cotabby-spell` (below): 166/166 edge cases, 23/23 sentence cases, 176 automatic fixes on three test lists with 0 wrong, per-keystroke cost p50 < 0.1 ms, 95% within 2.0 ms, 99% within 7.9 ms. Live test in the real app: 34/34.

Three things keep that cost down and the start short (all give results identical to the plain versions they replaced, which the tests pin):

- **Dictionary scans compare bytes.** The scans that run on every key (which words start like this, which start nearly like this) walk a bucket of several thousand words. They used to build a `Character` array per word and three table rows per comparison; an English word is ASCII, so its letters now sit end to end in one byte array and one set of rows serves the whole scan. The strip's own work per key fell from 1.21 to 0.43 ms, and the slowest spelling keystrokes from 4.7 to 2.0 ms (95%) and 11.2 to 7.9 ms (99%).
- **The index is built on all cores.** The delete-variants of every word and the sound keys of the common ones are worked out in parallel and filed in word order on one thread: about 0.4 s instead of 1.5 s, at user-initiated priority instead of utility. Until it is built there is no spelling help.
- **The word-pair table is read as bytes** (0.3 s to under 0.1 s).

Together the spelling engine is ready about 0.5 s after launch instead of 1.9 s. None of this shows in the live numbers below, which are dominated by the wait for the app being typed into; it is main-thread time given back to that app.

### Speed, measured live

`E2E_ONLY=speed Tools/e2e/live-smoke.sh` types ten sentences with misspellings into the test host and reads the app's own timeline. Counted from the key that finished the word, at 120 ms per key (about 100 words a minute):

| | median | 90% within | slowest seen |
|---|---|---|---|
| automatic fix typed | 16-17 ms | 33 ms | ~100 ms |
| spelling bar shown | 27-28 ms | 41 ms | ~100 ms |

Measured again on 0.3.1 (three runs): automatic fix typed, median 15-16 ms, 90% within 36 ms; spelling bar shown, median 30 ms, 90% within 41-48 ms. In the full live suite the strip's model answered in a median of 15 ms, and for 64 of 229 words the list for the next word was already worked out when the space was pressed.

Almost all of the median is waiting for the host app to show the key through Accessibility (about 12-15 ms in a native text view); Cotabby's own part is about 1 ms, because:

- the spelling work is done at the keypress, before anything else reacts to the key;
- when the host shows the key, a prepared fix or bar is acted on in that same main-thread turn (`handlePreparedTypoGateWithoutQueueing`) instead of being queued behind pending drawing;
- the fix's keys go out before any panel is closed, and panels do their window work one turn later (`CandidateListPanelController.place`);
- the word strip leaves a key alone when the spelling gate already owns that word.

The remaining slow cases (roughly one in ten above 35 ms) are the main thread blocked in the system's display flush or in an Accessibility read the host answers late. `E2E_SAMPLE=<file>` records stack samples during the run for digging further.

## American spelling and current words

The frequency dictionary leans British and is some years old: it has `neighbour`, `analyse` and
`travelling` and no `neighbor`, `analyze`, `traveling`, `favorite`, `canceled`, `jewelry`, `dataset`
or `onboarding`. For someone who spells the American way that had two effects: a slip was fixed to
the British word (`neigborhood` → `neighbourhood`, unasked), and the word strip could not offer the
American one at all.

- **The words.** `prediction_words_en.txt` holds about 1,200 words the dictionary lacks, found in the
  corpora the context table is built from: written in lowercase at least 25 times, more often than
  capitalized, and accepted by the system spell checker
  (`Tools/prediction/build_word_supplement.py`). The word strip uses all of them. The spelling
  dictionary takes only the common ones of five letters or more (about 260;
  `SymSpellCorrector.spellingLines`), because every word added there makes some slip look correct.
- **The spelling.** `american_spellings_en.txt` pairs about 850 British spellings with their American
  form (`Tools/prediction/build_american_spellings.py`: spelling rules, kept only where both forms are
  known words and the American one is at least as common in the corpora, then read by a person; that
  keeps `dialogue` and `glamour` and leaves out look-alikes such as `timbre`/`timber`). On a Mac
  whose region is the United States a fix or a suggestion in the British spelling is given in the
  American one (`AmericanSpellings`). Elsewhere nothing changes. To choose by hand:
  `defaults write com.jacobfu.tabby.dev cotabbySpellingStyle american` (or `british`), then restart.
  What you type yourself is judged as before, by the system's checker for your region.

Measured on 394 misspellings of 200 words drawn at random from the list, written by four writers who
were given only the words (`cotabby-spell --accuracy`):

| | Right word first | Fixed unasked | Unasked fixes that were wrong |
|---|---|---|---|
| before | 18.8% | 4.1% | 16 of 16 (to the British spelling or another word) |
| with the words | 81.5% | 34.3% | 6 of 135 |
| with the words and the American spelling | 85.3% | 34.3% | 2 of 135 |

On the general spelling tests nothing moves: 8,000 misspellings in sentences, right word first 73.0%
before and 73.1% after, the same 49.8% fixed unasked with the same number wrong; the other test
lists are within 0.3 points. In 40,000 words of untouched text, 24 are edited against 17 before, and
all 7 new ones are British spellings turned American (`favourite`, `travelling`, `colourful`), which
is what the app already did with `organisation`. The trained models were left as they are;
retraining them on the larger dictionary gave the same first-guess accuracy.

## Software-engineering vocabulary

The dictionary is general English: it has `server` and `database` but not `backend`, `config`,
`repo`, `async`, `kubectl` or `jsonb`, and it counts `docker` and `refactor` as rare words. For
someone who writes about software the strip then never offered the word being typed, and the
spelling engine flagged it or changed it into an ordinary word (`kuberntes` was offered `currents`).

`Tools/prediction/build_technical_words.py` holds about 1,130 terms (languages, tools, protocols, data
formats, cloud services, and the everyday jargon of code review and operations) and writes two lists:

- **`technical_words_en.txt`, for the word strip:** every term with a count and its usual capitals.
  The language model that orders the strip can now put `Kubernetes`, `JSON`, `GitHub`, `TypeScript`,
  `kubectl` or `repo` first where the text calls for it, shown the way it is written. A term that is
  also an ordinary word (`swift`, `spring`, `react`, `rust`) gets no capitals, so a sentence about
  the weather is not offered a programming language.
- **`technical_spelling_en.txt`, for the spelling dictionary:** the 660 terms the dictionary lacks
  that can be accepted as typed without hiding a real slip.
  These are no longer flagged (the system checker calls most of them misspelled), slips are fixed
  toward them (`frontned` → frontend, `josn` → json, `kuberntes` → kubernetes), and the sentence
  model leaves them as typed. A term that is one ordinary slip from a common word stays out on
  purpose: `aws` is how `was` comes out with two keys swapped, `iam` is `I am` run together, `util`
  is `until` with a letter dropped, and as dictionary words they would make those slips look right
  (the builder prints the ones it keeps out). The strip still offers them. Other short terms (`ttl`,
  `sdk`, `rpc`, `cdn`) go in at a count low enough that they are accepted as typed and never the
  target of a fix.

The counts are three tiers set by hand (used daily, weekly, now and then), not measured in a corpus;
where the dictionary also has the word the larger count is used, and a word the dictionary has keeps
its own count in the spelling dictionary.

Measured on ordinary text nothing moves: the 8,000 misspellings in sentences give the same result
with and without the lists (right word first 73.1%, fixed without asking 49.8% with the same 338
wrong), and the strip's four held-back sets give the same numbers as before (first suggestion right
while typing a word: 82.9%, 82.0%, 80.0% and 71.5%). It is on by default; to turn it off:
`defaults write com.jacobfu.tabby.dev cotabbyTechnicalVocabularyEnabled -bool false`, then restart
the app. To add your own terms, edit the script and run it (its header has the command); a term you
write twice is also learned by itself (see "Learns your words").

## Context table

`Tools/ngram/build_context_table.sh <work-dir>` downloads the corpora, holds out every 50th sentence of each, counts the rest in parallel (under a minute on 16 cores) and writes `next_word_model_en.bin`. Until 2026-11-12 the table came from Tatoeba alone (15 million words, 16 MB). Next-word prediction on held-out sentences, before any letter of the word is typed:

| Held-out text | Top guess right, Tatoeba-only table | Top guess right, five-corpus table | Keystrokes saved |
|---|---|---|---|
| Film subtitles (everyday speech) | 15.2% | 22.2% | 50.0% → 55.0% |
| News | 14.0% | 18.4% | 47.4% → 50.9% |
| Web pages | 12.9% | 16.2% | 48.2% → 50.9% |
| Tatoeba | 24.3% | 21.9% | 54.8% → 54.2% |

It is better on everything except the textbook-style sentences the old table was built from. For spelling, on typos placed in a mix of held-out sentences from four of the sources, the five-corpus table catches more wrong words (21.8% against 19.1% of swaps in a finished sentence, with fewer correct sentences flagged) and is level on misspellings (first guess right 80.9% against 80.1%). On Tatoeba sentences alone it is about two points behind the old table. The table is cut at 48 MB (`NGRAM_MIN_TOTAL=12`); the 58 MB cut is about one point better on next-word guesses and the 30 MB cut about one point worse.

## Auto-fix model

The ranker's score orders candidates; it is a poor measure of how likely the top one is to be right. `AutoFixConfidence.swift` turns the same evidence (edit distance, word frequency, sound match, the system checker's opinion, sentence context, mirrored letters, neighboring keys, and so on) into a probability for each candidate. The candidates are shown in that order, and the first is applied unasked when its probability clears a threshold. A known misspelling, a word that is a name, and a fix you have accepted three times keep the older score rule.

Trained on the Birkbeck misspelling corpora placed in held-out sentences (Tatoeba, subtitles, web and news, mixed), plus correct words the system checker flags (names, slang), where any fix is wrong. Measured on the held-out halves (test rows never tune anything):

| Test set | Fixed unasked, old rule | Fixed unasked, model |
|---|---|---|
| Typos in sentences (1,349) | 56.9%, 4.8% wrong | 61.3%, 3.4% wrong |
| Typos in an empty field (1,711) | 47.7%, 3.7% wrong | 68.3%, 3.4% wrong |
| Two words run together (591) | 28.1%, 12.0% wrong | 70.6%, none wrong |
| Wikipedia typos (1,075) | 58.8%, 1.7% wrong | 67.5%, 0.6% wrong |
| Hard words, aspell list (227) | 41.0%, 10.8% wrong | 44.9%, 3.9% wrong |
| Schoolchildren's spellings, holbrook (409) | 25.4%, 23.1% wrong | 24.7%, 14.9% wrong |
| Words the checker flags in untouched text (2,102) | 206 edited | 79 edited |

"Wrong" overstates the real rate: the corpora list `realy` under `ready` and `thorugh` under `thought`. The 79 edits in untouched text are almost all real slips in the subtitles and web pages themselves (`seperate`, `anyyhing`, `ofyou` → of you); the debatable ones are British spellings and compounds (`fertiliser`, `videogames`). First-guess accuracy in sentences rose from 76.9% to 80.9% (schoolchildren's spellings: 54.8% to 60.1%; run-together words: 76.1% to 98.0%). The sentences are harder than the Tatoeba-only set used before 2026-11-12, where the same pipeline scored 83.3% and fixed 65.5% unasked, so the two sets of numbers are not comparable. Word vectors (word2vec trained on the same sentences) were tried as an extra context signal and added nothing measurable on top of the n-gram table, so they are not shipped.

**Keyboard slips: measured, and the retrained model not shipped (0.4.4).** The training typos are
handwriting and spelling beliefs. A recorded day of one writer's typing was 77% one-edit finger slips
(a key beside the one meant 25%, a dropped letter 26%, an extra letter 20%, two letters swapped 18%),
and where the model's first candidate was right it fixed 82% of the swaps but only 22% of the
neighbouring-key slips. `build_dataset.py` now generates such slips on words of held-out sentences
(`keys-train`, `keys-test`), and every report includes the keyboard test:

| Keyboard test (7,362 flagged slips) | Trained without the slips, as shipped | Trained with the slips (weight 0.3) | Two models (short words without them) |
|---|---|---|---|
| Fixed unasked, wrong among them | 47.3%, 1.4% | 67.0%, 1.4% | 52.2%, 1.4% |
| Right first candidates that were fixed | 55.6% | 75.6% | 60.8% |
| Typos in sentences (1,313) | 62.7%, 3.2% | 62.1%, 2.9% | 61.6%, 2.8% |
| Typos in an empty field (1,711) | 69.0%, 3.6% | 64.2%, 2.9% | 64.0%, 2.8% |
| Words the checker flags in untouched text | 80 edited | 88 | 85 |
| Two real days: fixed unasked / changed to another word | 344 / 3 | 380 / 7 | 359 / 1 |

Trained with the slips, the model fixes far more generated slips but, on the two real days, its new
fixes of two- to four-letter forms were wrong 6 times in 43, where the generated test predicted 1 in
75: a generated slip of `form` is not the `fomr` a writer types for `from`. Keeping the short words on
a model trained without the slips removes those errors and most of the gain with them (a plain
retrain on today's engine already gives 353 of those 359). Neither clears the bar of "more fixes, no
more wrong ones, no more edits of untouched text", so in 0.4.4 the shipped model is unchanged (0.4.5
uses the retrained model another way, see "Two judges" below). The options stay
in `train.py` (`KEYS_WEIGHT`, `SHORT_TARGET_WRONG`, `SHORT_PLAIN`); with none set it trains as before.
What would help is the writer's own short-word slips as training rows, which the fuller training
record of 0.4.4 starts to collect.

A rule was tried on top of it and rejected as well: offer every form of up to four letters on the
bar and fix only a clean swap of two neighbouring letters (`teh`, `taht`). With the shipped model it
took away about ten right fixes on one recorded day (`tht`, `rght`, `clen`) and no wrong one, and it
contradicted seven regression cases where the words before settle a short form (`they wher` → were,
`she hit her hed` → head). The wrong short fixes of that day came from the certain-misspellings table
and from habits, not from the model, and those are handled where they arise: `thay` left the table,
and a fix the writer replaces or undoes now takes the habit down a step.

### Two judges (0.4.5, off unless turned on from 0.4.7)

**From 0.4.7 the second judge is off.** It was on in 0.4.5 and 0.4.6. The writer it was built for used 0.4.5 for part of a working day and went back to 0.4.4: more words changed unasked cost more attention than the bar they replaced. That day replayed through the engine (`cotabby-spell --replay --adapt`, `SECOND_JUDGE=1` for the second column):

| | Second judge off | Second judge on |
|---|---|---|
| Words the writer fixed, fixed without asking (of 244) | 117 | 124 |
| ... changed to another word than the one meant | 3 | 5 |
| Words the writer left as typed, changed without asking (of 3,014) | 36 | 57 |

Seven more right fixes, two more wrong ones, and 21 more changes to words the writer had left alone. In the app that day 0.4.5 changed 21 words per 100 typed without asking (spelling and capitals, 203 words) against 14 on 0.4.4 (3,711 words). The model and its code stay in the app: `defaults write com.jacobfu.tabby.dev cotabbySecondAutoFixJudgeEnabled -bool true` and a restart turn it on, and `Tools/cotabby-spell/cases-second-judge.txt` keeps its cases. What follows describes it as shipped in 0.4.5.

The bar set for 0.4.4, "not one more wrong fix", was too strict for what the writer asked for: more
slips fixed without a question, with a wrong fix now and then accepted as the price. Replacing the
model failed for a narrower reason than its confidence: trained with finger slips it also *orders*
the candidates of a few ambiguous forms worse (`sayed` as `stayed` with a dropped letter, where the
writer meant `said`), and the first candidate is the word that gets typed.

So the order stays with the first model, and the retrained one is bundled beside it as a second
judge (`autofix_keyboard_en.json`, read by `TypoGateInputs.secondOpinion`). It is asked only about
the candidate the first judge put first, and its confidence counts only when

- it puts that same candidate first itself,
- that candidate's score leads every other by the margin under which the bar shows a list (0.15),
  so `agen` (again, agent) and `sayed` (said, stayed) stay questions, and
- no other candidate sounds exactly like what was typed.

Everything the first judge fixes alone is fixed as before; the second can only add fixes. It is
trained with the slips at weight 0.3 and a stricter bar for forms of up to four letters that are not
a plain swap (2% wrong out of fold, 4% for the rest); the command is in `Tools/autofix/run.sh`.

Measured through the real gate (`cotabby-spell --accuracy`, `--clean`, `--replay --adapt`), first
judge alone against both:

| | First judge alone (0.4.4) | Two judges (0.4.5) | Of the added fixes, wrong |
|---|---|---|---|
| Two recorded days: slips the writer corrected, fixed unasked (663) | 342 | 375 | 0 of 33 |
| Two recorded days: fixed to another word than the one meant | 3 | 3 | |
| Two recorded days: words left as typed that are changed (3,398) | 91 | 108 | 15 are slips left standing, fixed right; 2 are one-word fragments nobody can judge |
| Other writers' misspellings in held-out sentences (8,000) | 49.5% | 56.6% | 10 of about 570 |
| Generated finger slips in held-out sentences (8,000) | 43.5% | 54.9% | 13 of about 910 |
| Wikipedia typos, bare words (1,097) | 66.3% | 67.7% | 1 of about 15 |
| Birkbeck misspellings, bare words (15,153) | 34.9% | 35.9% | 45 of about 150 |
| Schoolchildren's spellings, bare words (429) | 23.8% | 25.6% | 1 of 8 |
| 40,000 words of untouched text: edited | 24 | 26 | |
| Engine time per key, 95% within (regression cases) | 1.85 ms | 1.86 ms | |

Read it this way. In a sentence, where the app always is, about 98 of 100 added fixes are right and
the share of wrong ones among all automatic fixes falls (6.5% to 5.9% on the misspelling sentences).
On a bare word with nothing before it the second judge adds little and 3 in 10 of that little is
wrong: a spelling by ear that lands one key from another word (`brigth` meant as `bridge`). The cost
is real and small: on the held-out sentences about one more wrong fix per 800 misspelled words.

The margin and sound conditions were chosen with a look at the two recorded days, so those two rows
are not a clean test. The held-out rows were run once, afterwards, and nothing was tuned on them.
A writer who undoes fixes raises the threshold for both judges at once
(`adaptedAutoApplyMinimumConfidence`), and an undone fix is never made again for that word.

## Wrong-word model

`WrongWordDetector.swift` gives every real word in a finished sentence its alternatives (a listed confusable, a same-sounding word, or a common word one edit away, never a plain plural or past tense) and asks a tree model whether one of them fits the sentence much better. Trained on real-word errors from the Birkbeck corpora and the listed confusables, swapped into held-out sentences; every other word of every sentence is a negative. The threshold is set by how many *correct* sentences get a flag.

| Held-out test (8,040 swapped, 28,513 correct sentences, four sources) | Caught | Correct sentences flagged |
|---|---|---|
| Finished sentence, old rule (listed confusables with pair counts) | 8.2% | 1.28% |
| Finished sentence, model | 21.8% | 0.35% |
| At the caret, old rule | 6.5% | 0.82% |
| At the caret, model (nothing typed after the word yet) | 14.4% | 0.32% |

The same model also judges each word right after it is typed, with a stricter threshold because nothing to its right exists yet, so a line that never ends in a period still gets checked (`I want to no` → know). A word that only the rest of the sentence can settle (`I went their` could become `their way`, `we need to by` could become `by then`) waits for the sentence pass.

About half the swaps in that test are not reachable at all (two or more edits away, or noise in the corpus). On 27 hand-written sentences with common slips it catches 20 (old rule: 7), with no flag on 10 correct ones. Flags go to the review card; they are not applied unasked, because even above 90% confidence about 1 correct sentence in 1,250 would be silently changed (`fan` → fun). Still missed: words that need meaning rather than neighbors (`a grate day`, `pulled a mussel`), and `I am form London` since the retrain on mixed text.

Each model file names its inputs. After changing the ranker, `AutoFixFeatures`, `WrongWordDetector`, or the context table, retrain both (about seven minutes), or the app falls back to the hand rules:

```sh
Tools/ngram/build_context_table.sh ~/cotabby-work                # only to rebuild the context table (1.2 GB of downloads)
TARGET_WRONG=0.04 Tools/autofix/run.sh ~/cotabby-work             # trains and writes both models
TARGET_WRONG=0.04 Tools/autofix/run.sh ~/cotabby-work --report-only   # report without writing
COTABBY_RESOURCES=<copy of Resources> Tools/autofix/run.sh <dir>  # score a candidate table or dictionary on the side
$CLI --rank "I think teh "                          # candidates, and the model's probability
$CLI --no-model --accuracy <file>                   # compare with the score rule
$CLI --proofread "He was to tired to walk."         # the sentence pass, wrong words included
```

## Word strip language model

The n-gram table sees the last three words of the current sentence. That is enough for `would like to`
and blind to everything that sets a tense or a subject: `Yesterday`, the verbs earlier in the
sentence, the paragraph before. So the strip is ordered by a language model that reads back up to
1,600 characters of what you have written.

- **Your last sentences first.** In a short field (a chat box, a comment) the model is first shown
  the sentences you finished lately, up to about a page (`RecentWriting`), then the field's text. A
  field with 800 characters of its own is read alone. The page changes its beginning only once in
  many sentences, so the model's memory of it stays valid and a key costs what it did before.
- **Once per word, not per key.** The model's answer depends only on the text before the word being
  typed, so every letter of a word reuses one answer. One pass takes 11 ms on its own and 15 to 25 ms
  inside the running app.
- **Ready at the space.** While you type a word's last letters the model already works out the list
  for the word after it (for the word as typed if it is one, else for the strip's first word), so the
  next list is there when the space is pressed instead of one pass later
  (`WordLanguageModelService.lookAheadKey`). It runs only when nothing for the current word is waiting.
- **No second redraw.** When the answer is not there yet, the strip waits up to 50 ms for it instead
  of showing the table's order and swapping it.
- **How far back it reads.** A text up to 1,600 characters is read whole; a longer one loses its
  beginning in steps of 800 characters counted from the start, so the model re-reads once per 800
  characters typed (about 25 ms), not once per sentence as before
  (`LanguageModelContext.Reach`). Reading further back than the last four sentences is worth 2.6
  points of first-suggestion accuracy on long text.
- **From pieces to words.** A model predicts pieces, not words. A word's probability is its first
  piece's probability times the word's share of that piece; once the typed letters narrow the field
  to words sharing a piece (`shin`, `shins`, `shiny`), one more pass gives the exact numbers for them
  (`Support/Prediction/WordLanguageModel.swift`). Models that cannot take a piece back out of their
  memory (Qwen 3.5) skip that pass.
- **Words the dictionary lacks.** The model can only put a word first that is in its list, and the
  spelling dictionary leans British and predates current vocabulary. `prediction_words_en.txt` adds
  about 1,200 everyday words it lacked (`neighbor`, `favorite`, `traveling`, `mom`, `you've`,
  `dataset`, `onboarding`) and gives the dictionary's contractions their real counts (it carries
  `that's`, `you're` and `don't` all at one placeholder).
- **Your own words.** A name or term the text has already used (`Priyanka`, the project `Lantern`,
  `cutover`, `ETL`) is offered again, spelled and capitalized as you wrote it
  (`Support/Prediction/TextVocabulary.swift`). A name counts from its first use; a lowercase word
  needs two, so an uncorrected slip is not offered back. Typed again, such a name is first at 91% of
  the moments after its first letter; before, it was never offered.
- **One spelling.** On a Mac whose region is the United States, `travelling` and `traveling` are one
  suggestion, in the American spelling (see "American spelling and current words").
- **Near misses.** A word that does not start with the typed letters (`small` for `smalle`) is charged
  heavily, so it only comes first when nothing likely starts with them (`necc` → necessary).
- **Which model:** the best one installed (see "Recommended setup"). Nothing is downloaded for this;
  all of them are files the app already uses for ghost text or the sentence pass.
- **Speed of everything else is unchanged:** see "Speed, measured live".

Results on the held-back long test documents, `cotabby-spell --typing` (first suggestion is the word):

| Letters typed | 0 | 1 | 2 | 3 | 4 | while typing a word | all moments | right verb form first |
|---|---|---|---|---|---|---|---|---|
| word table only | 12% | 32% | 40% | 52% | 55% | 44% | 36% | 53% |
| Gemma 4 E2B | 38% | 71% | 83% | 90% | 93% | 83% | 72% | 94% |
| Qwen 3.5 2B base | 34% | 67% | 79% | 86% | 88% | 79% | 68% | 90% |
| Qwen 3.5 0.8B base | 31% | 63% | 76% | 84% | 87% | 76% | 65% | 89% |
| built-in sentence model | 22% | 52% | 67% | 79% | 85% | 69% | 57% | 84% |

On the held-back short passages Gemma 4 E2B scores 82% while typing a word and 70% over all moments
(0.2.0: 82% and 70%); on the long documents 0.2.0 scored 81% and 70%. Before any letter is typed no
model gets far past a third: many words are possible there. Larger models were measured and not made
the default: a 12B model adds about three points while typing for two and a half times the time per
word and twice the memory. Everything that was tried, the test data and how to run it are in
`Tools/prediction/README.md`.

### Learning the writer

The strip was right on written test documents and far less so on a real writer's working day:
after one typed letter the first suggestion was right 70% of the time on the documents and 44% on
the day's sentences. Three faults, three fixes; the full account with what was tried and dropped
is in `Tools/prediction/README.md` ("Round three").

| First suggestion right | 1 letter | 2 letters | 3 letters | all moments |
|---|---|---|---|---|
| A real day of work sentences, 0.4.2 | 43.9% | 53.7% | 66.3% | 46.0% |
| now | 53.5% | 64.9% | 74.6% | 53.7% |
| Ten invented writers the design never saw, before | 54.3% | 66.3% | 76.1% | 58.2% |
| now | 63.4% | 75.9% | 84.3% | 65.8% |
| General documents (nothing to learn), before | 71.0% | 83.0% | 90.2% | 71.7% |
| now | 70.4% | 83.0% | 90.1% | 71.5% |

- **Not fitted to one person.** Every number in the design was chosen on five invented writers in
  five jobs, checked on five others, and scored once on ten more (a nurse, a paralegal, a kitchen
  manager, engineers, a bookkeeper…). All ten gained, 5 to 9 points. The real day was only ever
  scored, never tuned on. The general documents are the price check, and they lose 0.2 points.
- **It grows with use.** For a word you have typed ten times or more the first suggestion is right
  about four times in five; for a word it sees for the first time, less than half the time. One
  day of sentences is mostly first times, so expect it to keep improving over the first weeks.
- **Guards.** A spelling nothing vouches for is never counted. A word used many times in one sitting (half an hour of writing) counts as three uses of it, so a pasted page or one busy afternoon does not become a habit. Habits are added to the
  model's score in small amounts and cannot overrule it where it is sure. The recent sentences are
  only ones the proofreader would not change, and a pasted block longer than half a page is not kept.
- **Not covered yet.** Counts do not fade, so the vocabulary of a job you left stays boosted until
  "Clear Learned Words, Phrases and Fixes". Text you paste and then send is learned like text you typed.

## Sentence model

When a sentence is finished, a small language model fine-tuned for spelling rereads it. Words it is
sure of are typed in place (green flash, Cmd+Z undoes and it will not try again); words it is less
sure of go on the review card. It runs after the local sentence pass and catches what rules and
word lists cannot: misspelled names and technical terms (`I drive a Tyoda Corola to work.` →
`Toyota Corolla`), and more wrong real words.

- **Model file:** `spelling-qwen3-0.6b-q8_0.gguf` (639 MB, about that much memory while the app runs).
  The app looks in `~/Library/Application Support/Cotabby Dev/SentenceModel/` first, then inside its
  own bundle, which is where a downloaded release carries it. A build from source has neither until
  the file is put in the first place. No file, no model stage: nothing else changes.
  `Tools/sentence-model/README.md` has the recipe.
- **Code:** `Support/Spelling/SentenceModelCorrection.swift` (decoder and gate, pure),
  `Services/Spelling/SentenceModelService.swift` (llama.cpp model of its own, separate from ghost
  text), `SentenceCheckController.startModelPass`.
- **Bars** (`SentenceModelGate.Bars`): typed in place from 0.9 (0.95 when the typed word is itself a
  known word), offered from 0.6. Punctuation changes and answers with a different word count are
  ignored.
- **Two limits on what it may type** (`SentenceModelGate.WordChecks`, since 0.4.0): only a word the
  app's dictionary or your own vocabulary has is typed in place, so a term the dictionary lacks is
  not turned into another word it lacks (`kubectl` into `kubelet`); such a change is asked about at
  most. And a word you kept when a fix was offered or undid a fix of, and any term of the bundled
  software vocabulary, is never changed or asked about. (0.4.0 also left alone every word in your
  learned vocabulary. That file can hold a misspelling you never noticed, which then could not be
  fixed, so 0.4.1 took it off the list.) On the sentences below this moves 0.4 to 0.8 points of
  misspellings from "typed in place" to "asked" (74.1% to 73.7%, 72.5% to 71.7%).
- **Speed, live** (M3 Max, no developer overlay): a correct sentence is cleared in about 35 ms, a
  one-word fix is decided in about 60 ms, a two-word fix in about 80 ms. The answer is dropped if
  the writer has already typed past the sentence (at 120 ms a key most fixes still land; at 70 ms a
  key most are dropped, text untouched).
- **Typing through a fix is safe.** While the app deletes and retypes, the writer's own key-downs
  are held by the active event tap and replayed in order right after (`InputMonitor`
  `holdTypingWhileEditsDrain`, `HeldKeyReplayer`). Without this, a key landing between the
  backspaces shifted the rest of the fix by one character (`Tyoyota`, a lost letter); the same hold
  now covers word fixes and the local sentence pass. `E2E_ONLY=flow` tests it.
- **Checked again on sentences written later** (the misspelled copies of the prediction test
  passages, by twenty writers, none of it seen in training): of 1,265 sentences with misspellings and
  491 without, 74.1% of misspellings typed in place, 0.4% of them wrongly, no correct sentence
  touched; on the tuning passages 72.5%, none wrong, 1 of 135 correct sentences touched. A bar of
  0.85 instead of 0.9 would fix four points more and make wrong fixes about half again as common
  (0.40% to 0.67%), so the bars stay.
- **Measured through the app's own runtime** on the 1,040 sentences below, with the bars above:
  typed in place, 79.7% of misspellings (0.3% wrong), 22.7% of wrong words, 61.5% of names and
  terms, 0.1 correct words changed per 1,000 and no correct sentence touched. With the offered words
  accepted too: 90.7% / 42.7% / 80.8%.

### How it was chosen

The question: would a small language model that rewrites each finished sentence beat the pipeline
above? Measured on 1,040 held-out sentences (300 with a misspelling, 300 with a wrong real word,
400 correct, 40 hand-written with names and technical terms). Scripts and the rebuild recipe are in
`Tools/sentence-model/`.

| System | Misspellings fixed | Wrong words fixed | Names and terms fixed | Correct words changed |
|---|---|---|---|---|
| Sentence pass above, applied without asking | 60.7% | 0.8% | 43.6% | 1.4–2.3 per 1,000 |
| Sentence pass above, every suggestion accepted | 80.9% | 26.2% | 51.3% | 4.3 per 1,000 |
| Qwen3.5 0.8B chat model, untuned, as a rewriter | 78.6% | 28.5% | 89.7% | about 100 per 1,000 |
| Qwen3 0.6B fine-tuned, changes it is ≥ 90% sure of | 80.7% | 28.3% | 61.5% | 0.2 per 1,000 |
| Qwen3 0.6B fine-tuned, changes it is ≥ 80% sure of | 87.0% | 35.0% | 69.2% | 0.7 per 1,000 |
| Qwen3 0.6B fine-tuned, every change | 94.0% | 52.0% | 84.6% | 4.1 per 1,000 |

(The first two rows leave out each sentence's last word, which the word-level check handles as it is
typed; the model rows include it.)

- **An untuned chat model cannot be trusted to rewrite.** It knows the names (`Tyoda Corola` →
  `Toyota Corolla`) but rewords one correct sentence in five. A 9B model, on the 122 sentences it
  got through, drifted the same way.
- **Fine-tuning on (typed → correct) pairs fixes the drift.** 160,000 pairs from the training corpora,
  a third left untouched so copying is the default, the rest with one to three errors: recorded
  misspellings (Birkbeck dev half), real-word slips, and made-up slips that also hit names. LoRA
  rank 16 on all layers, 4,000 steps of 16, about 35 minutes on an M3 Max.
- **The model's own probability is the gate.** A changed word is kept when the lowest probability of
  its pieces clears a bar; an answer with a different word count is dropped whole (4 of 1,040).
- **Speed comes from not writing what does not change.** The sentence as typed is checked in one
  pass and pieces are only generated where the model disagrees, then the rest is checked again in one
  pass. Same output as plain decoding. Median 45 ms per sentence, 27 ms for a correct one (MLX,
  M3 Max); plain decoding takes 159 ms.
- **Names depend on the training pairs.** The first fine-tune learned to leave unfamiliar names
  alone (67% on the hand-written set); misspelling a name or long technical word in half the
  corrupted sentences brought that to 85% before the gate.
- Run after the current sentence pass instead of in place of it, the model at the 90% bar fixes
  71.5% of the misspellings and 27.7% of the wrong words the pass left, changing 0.1 correct words
  per 1,000.

Also measured: a tiny masked model as one more opinion for the wrong-word trees. Its score for the
typed word against each alternative, added as features, lifts wrong words caught in a finished
sentence from 21.8% to 34.7% at the same false-alarm rate (0.35% of correct sentences). A 13.5M
model (`google/electra-small-generator`) does as well as an 82M one (`distilroberta-base`, 34.6%).

Qwen 3.5 0.8B, the model the app already downloads for ghost text, could not be fine-tuned with
MLX on this machine (about 4 s a step, then out of memory), which is why the fine-tune uses Qwen3.

## Setup notes

- **Turn off macOS autocorrect** (Settings → Writing → macOS Autocorrect has a button). Two autocorrects fight over the same word.
- Low Power Mode pauses only the on-device ghost-text model; spelling keeps working.

## Testing

**One command for everything that needs no screen:** `Tools/check.sh` runs lint, the unit suite (with
the real-model tests when a strip model is installed), the regression suites on the command-line
tool, and a check that the generated word lists match their scripts, all side by side, and ends with
one row per stage and `ALL PASS` or `FAILED`. It takes about as long as the unit suite alone.
`FAST=1` leaves out the tests that load a language model; `REPLAY=<export.jsonl>` also types that
training export again through the engine. Run it before every commit. Only the on-screen suite
(further down) is left out. The pieces it runs, should you want one by itself:

```sh
# Decision engine, same code as the app
xcodebuild -project Cotabby.xcodeproj -scheme cotabby-spell -configuration Release \
  -derivedDataPath ~/Library/Developer/Xcode/DerivedData/CotabbyFork-CLI build
CLI=~/Library/Developer/Xcode/DerivedData/CotabbyFork-CLI/Build/Products/Release/cotabby-spell
$CLI "I don't know wich |"                          # one decision (| is the caret)
$CLI --suite Tools/cotabby-spell/cases.txt          # word-level edge cases
$CLI --sentences Tools/cotabby-spell/sentences.txt  # sentence pass
$CLI --accuracy Tools/cotabby-spell/severe-heldout.txt
$CLI --proofread "i think teh the plan works."

# The whole pipeline inside the test process (real coordinator, dictionary and both models; only the
# text field and key injector are stand-ins): SuggestionCoordinatorSpellingModelTests.
xcodebuild test -project Cotabby.xcodeproj -scheme Cotabby -destination 'platform=macOS' \
  -derivedDataPath ~/Library/Developer/Xcode/DerivedData/CotabbyFork-Check CODE_SIGNING_ALLOWED=NO \
  -only-testing:CotabbyTests/SuggestionCoordinatorSpellingModelTests

# The word strip the same way, with a real model and no screen: the production predictor and the real
# model service behind the real controller, typed into key by key, with only the text field, the panel
# and the key injector stood in (the `test_realModel_...` cases of WordPredictionControllerTests, and
# WordLanguageModelLiveTests for the service alone). They run when a model file is named, and work
# on a locked Mac, where the live test below cannot.
TEST_RUNNER_WORD_LM_FILE="$HOME/Library/Application Support/Cotabby Dev/LlamaRuntime/gemma-4-E2B.i1-Q6_K.gguf" \
  xcodebuild test -project Cotabby.xcodeproj -scheme Cotabby -destination 'platform=macOS' \
  -derivedDataPath ~/Library/Developer/Xcode/DerivedData/CotabbyFork-Check CODE_SIGNING_ALLOWED=NO \
  -only-testing:CotabbyTests/WordPredictionControllerTests -only-testing:CotabbyTests/WordLanguageModelLiveTests

# The training examples for a raw training log at any path (what Export writes), and a summary of an
# export: how often the strip had the word, which fixes were undone, what the sentence model left.
$CLI --training-export "$HOME/Library/Application Support/Cotabby/training-log.jsonl" > /tmp/export.jsonl
python3 Tools/training/summarize.py /tmp/export.jsonl

# An export typed again through the engine as it is now: every sentence word by word as you first
# typed it, then the sentence pass, compared with what you ended up with. --adapt replays in order
# and teaches the engine after each sentence what the app would have learned from it; --show lists
# the words (never sentences) it missed or changed. This is the check that a new build still works
# on your own writing. It is for checking, not for tuning against (see Tools/cotabby-spell/Replay.swift).
$CLI --american --replay ~/Downloads/cotabby-training.jsonl --adapt \
  --sentence-model "/Applications/Cotabby Dev.app/Contents/Resources/spelling-qwen3-0.6b-q8_0.gguf"

# Build + install Cotabby Dev, then drive it live. The live test types into its own test host app
# (Tools/e2e/TestHost), never your apps or documents, and restores your Cotabby history afterwards.
# The keys are posted by Cotabby Dev itself (Services/Input/E2EKeyDriver.swift, active only when
# launched with -cotabby-e2e-commands, and only while the test host is the frontmost app), so the
# terminal that runs the script needs no Accessibility permission. It stops with SKIP if the screen
# locks or another app comes to the front.
Tools/install-dev.sh
Tools/e2e/live-smoke.sh                       # everything, about three minutes
E2E_ONLY=speed Tools/e2e/live-smoke.sh        # key-to-fix timings only (E2E_PACE=<ms per key>)
E2E_ONLY=tense Tools/e2e/live-smoke.sh        # the word strip's verb forms (needs the CLI; COTABBY_SPELL=<path>)
E2E_PAUSE_OTHER=1 Tools/e2e/live-smoke.sh     # quit the released Cotabby for the run (it types into the test window)
E2E_ONLY=toggle Tools/e2e/live-smoke.sh       # the on/off shortcut only
E2E_ONLY=steady Tools/e2e/live-smoke.sh       # the strip in a slow app, after - and /, left alone, in a field that changes its frame
E2E_ONLY=training Tools/e2e/live-smoke.sh     # the opt-in training record (on for that run only)
# A picture of Settings at one setting, taken by the app of its own window only:
E2E_ONLY=settings E2E_SETTING=trainingData E2E_SETTINGS_HEIGHT=2200 E2E_SHOT=/tmp/settings.png Tools/e2e/live-smoke.sh
# A picture of the test window with a panel up, taken by the app itself (it holds Screen Recording):
# the word strip by default, or whatever E2E_SHOT_TEXT brings up; E2E_HOST_LOOK=light|dark sets the
# window behind it.
E2E_ONLY=shot E2E_SHOT=/tmp/strip.png Tools/e2e/live-smoke.sh
E2E_ONLY=shot E2E_HOST_LOOK=light E2E_SHOT_TEXT="we need a recipt" E2E_SHOT=/tmp/bar.png Tools/e2e/live-smoke.sh
```

The panels are glass (`UI/Components/PopupChrome.swift`): Liquid Glass on macOS 26 with only a light
shade over it, so what is behind the panel shows through blurred, and a behind-window material on 14
and 15. A panel of an app that is not in front gets blur but no lens effect from the system, so the
depth is drawn: a lit rim, a gloss, and a shaded lower edge. The selected slot is a raised white key
with dark text. On macOS 26 the panel turns light over a light window and dark over a dark one, and
the text follows. Checked by picture (spelling bar and word strip) over white, dark and colorful test
windows; the macOS 14–15 fallback compiles but has not been run.

## Battle test (0.4.3)

Before 0.4.3 the whole app was attacked on purpose: 36 readers went through the code one area each,
28 testers drove the real engine from the command line with inputs of one kind each (contractions,
code, names, mix-ups, dyslexic spellings, chat shorthand, capitals, numbers, symbols, other
languages), and 36 skeptics then tried to reproduce or refute every report. Of 172 reports 93 were
confirmed, 55 refuted or intended, the rest unproven. What was fixed, each with a test that failed
before:

- **A sentence fix could delete too much next to an emoji.** Deletions were counted in UTF-16 units
  and typed as Backspace keys; an emoji is one key and two to seven units. Keys are now counted as
  the field's own text needs them, and where that depends on the app (letters with a separate
  accent mark) nothing is edited.
- **The sentence pass rewrote code-like text.** `/etc/passwd` became `/etc/passed`, `i7` and `i18n`
  got a capital `I`, `a,b,c` and `TL;DR` were respaced. A token that is part of a path, a dotted or
  hyphenated name, a flag, or touches a digit is now neither fixed nor offered. `must of` and
  `might of` are rewritten only where they are certainly verbs, and a doubled name (`Bora Bora`)
  stays.
- **Capitals.** `OAuth`, `GHz` and `JUnit` are left alone; `IPhone` becomes `iPhone`. A command or a
  lowercase term typed first on a line keeps its case (`pwd`, `git`, `kubectl`, `json`). A word
  after `eg.` or `ie.` is not capitalized.
- **Words with two readings are no longer forced to one.** `wher`, `whos`, `brot` and a few more
  left the table of certain fixes and go to the bar. About 200 software terms were added, and
  short ones (`ttl`, `sdk`, `rpc`) are accepted as typed.
- **The strip.** One acronym no longer makes every suggestion ALL CAPS, fragments (`th`, `s`,
  `didn`) are never offered, ordinals and hyphenated words no longer silence it, and no strip
  shows while the caret is inside a word. A pick refuses to type when the field is not the text
  the strip was drawn for, and adds no space before text that is already there.
- **Only what you just typed is corrected.** A click into a document that ends in a misspelled
  word used to get that word fixed when a background event arrived; fixes now need a key of yours.
- **Settings do what they say.** Reset All Settings resets every switch and brings a hidden menu
  bar icon back. The clear button also forgets accepted fixes and kept words. The training pane
  shows what is on disk. Turning the strip off stops its learning.

- **Undoing a fix by retyping the word is learned every time.** Found by the on-screen run of 0.4.3
  itself: a Backspace that lands between Cotabby's read of a field's selection and its read of the
  text makes the caret seem to lie past the end. That was taken for the field going away, which
  ends the focus session and with it the watch on the fix just made, so the word typed back was
  fixed again. The field is now read once more before that is believed. The race shows up once in
  a few hundred Backspaces, so the test host serves one such read on request: with the second read
  the undo is kept, and a build without it fails the same case the way the release run did.

Known and not fixed: a capitalized `Ive` (a name) is still read as `I've`; a few two-edit slips
pick the commoner neighbour (`was bord` → born); `asan` is read as `as an`; text you paste and send
is learned like text you typed; counts of words you no longer use do not fade.

## A day of real typing (0.4.4)

The first full day recorded with 0.4.3 (1,043 records from chat and browser windows: 130 saved
lines, 1,099 words with a strip record, 1,886 spelling decisions) was read by twelve analysts, one
angle each, and their main claims were checked against the code and on screen. What it showed, and
what 0.4.4 does about it:

| What the day showed | What changed |
|---|---|
| The strip was redrawn only once the app reported a key. In an app that is slow at that, it stood behind the word; after `-` or `/` it still completed the word before, because only letters, spaces and apostrophes were followed, and because a slow app's older text was taken for the newest | The strip is drawn from every key, for the text the keys leave (`TextFromKeys`), and a read of the field that is only an earlier state of those keys is recognised and waited out, by the strip and by the spelling check |
| A text box that changes its frame (a message box growing a line) counted as another field: the strip vanished and Tab typed a tab | The same Accessibility element under a new number is the same field |
| A Tab pressed before a slow app had reported the last letter was swallowed and typed nothing | The pick waits up to half a second for the field and then types |
| From the first slipped letter of a word every key drew a spelling bar and took the strip down: 1,173 bars, two in three with another first word than the one before, seven in ten gone within 200 ms. 257 of the 325 words whose strip stopped before their last letter were this | Inside a word the bar waits for a pause of 0.3 s; the strip stays, and offers the word a slip away from the letters typed |
| With a slip in the first letters the strip listed only rare words that start with them (`habitat` for `hab` when `have` was meant): 168 words | The language-model ordering gets the near misses as their own list. After a slip the word meant is listed 82.1% of the time (was 76.7%) and first 71.4% (was 68.9%); text typed right loses 0.1 point of first-suggestion accuracy |
| The sentence pass needs `.`, `!` or `?` and a space. 106 of 130 lines ended in nothing and were sent with Return: it ran on 4, and 105 errors were left standing | A line with no closing mark is proofread whenever the writer pauses in it (from five words; its last word waits for the next look). Replayed on that day's lines the pass makes 7 right fixes and 1 doubtful one in words the writer left as typed |
| One product name was written 25 times and flagged 24 times, with the same wrong fix offered each time. Nothing learned from typing past the bar | A flagged word left standing in three finished lines is kept. On that day the name is flagged 3 times instead of 17 on a fresh install |
| 305 of 1,067 bundled software terms were flagged one letter before they were complete (`debounc`), because "could still become a word" only asked the 30,000 commonest words | The check also asks the software terms and the words the writer keeps |
| 8 of 10 wrong automatic fixes left no trace: the writer replaced the fix with a third word, which is not an undo | Recorded as `autoFixReplaced`, counted as a wrong fix, and the right word is learned |
| The strip and the bar had clocks of 8 and 10 s that restarted whenever the panel was drawn, also with nobody typing | One clock, five seconds from the last key, and a panel that went away stays away until the next key |
| One undo marked a slip as "meant as typed", also when the fix was a habit made dozens of times: the commonest slip of the day stood unflagged after one stray undo | An undo takes a habit down a step (it leads the bar and is automatic again after one more use) instead of switching it off |
| A word retyped from one character further back than it began (the space before it deleted too) taught nothing | The watch on that word holds while the writer deletes back past it |
| Before any letter, the strip sometimes offered the word just written again (after `read/`, `read`) | The word just written is not offered as the next word |
| The record lost lines, last words, and most strip steps | See "Training data" |

Looked at and not changed, because the day's numbers argue against it:

- **Lowering the auto-fix threshold.** Between 0.60 and 0.75 about one first candidate in five was
  wrong, and the wrong fixes that were made sat at 0.78 to 0.92 among the right ones.
- **Ordering the strip by keys saved.** The writer takes the first slot (86% of 259 picks, after two
  or three letters); ordered by keys saved, the word they picked would have stood first 47 times
  instead of 205.
- **Dropping completions with one or two letters left.** It would have cost 17 to 41 of the picks.

Still open: wrong real words (`its` for `it's`, `form` for `from`) are mostly left to the sentence
model, which fixes some at a pause and none in the last word of a line; and a sentence sent with
Return right after its last word gets no look at that word.

## Building from source on another Mac

```sh
git clone https://github.com/AmirFone/cotabby && cd cotabby && git checkout groq
Tools/release/fetch-models.sh     # the word table and the sentence model: too large for git
Tools/install-dev.sh              # builds "Cotabby Dev", installs it in /Applications, opens it
```

Needs Xcode and `xcodegen` (`brew install xcodegen`; run `xcodegen generate` if the project file is
out of date). `install-dev.sh` signs with a local identity when it finds one and ad hoc otherwise;
with an ad hoc signature macOS asks for the Accessibility and Input Monitoring grants again after
each rebuild. The downloadable release avoids all of this.

## Releasing

```sh
Tools/release/package-dmg.sh 0.2.0   # builds, puts the sentence model in the app, signs, writes the .dmg
```

Upload the image together with `next_word_model_en.bin` and the sentence model file, which
`Tools/release/fetch-models.sh` downloads for source builds.

The script prints the image's path (outside the repo) and its SHA-256. Install that app and run
`Tools/e2e/live-smoke.sh` against it before uploading. Tags are named `fork-v<version>`: a tag that
starts with `v` and a digit would start upstream's release workflow, which needs upstream's signing
secrets.
