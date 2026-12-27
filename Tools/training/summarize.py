#!/usr/bin/env python3
"""Reads a training export (Settings -> Writing -> Training Data -> Export) and says where Cotabby
was right and where it was not: the word strip, the fixes made without asking, and the sentence pass.

    python3 Tools/training/summarize.py ~/Downloads/cotabby-training-2026-11-18.jsonl [--examples 5]

It reads the `steps` each sentence carries (see "Training data" in FORK.md). An export written by
0.3.1 or earlier has no steps; the outcome counts are still printed for it. Nothing leaves the Mac.
"""
import argparse
import collections
import json
import re


def share(part, whole):
    return f"{part} of {whole} ({100 * part / whole:.1f}%)" if whole else "none recorded"


def print_problems(examples):
    """The writer's own notes, whole: each is a thing to make happen again and fix."""
    for example in examples:
        note = example["problem"]
        moment, recent = note["moment"], note["moment"]["recent"]
        print(f"PROBLEM {example.get('day')} {note['kind']} in {moment.get('app')} (version {note.get('version')})")
        print(f"  said:   {note['text']}")
        print(f"  showed: {', '.join(moment['shown']) or 'nothing: ' + moment['status']}")
        print(f"  text:   {moment.get('textLength')} characters above, ends {(moment.get('before') or '')[-80:]!r}")
        print(f"  last 30 s: {recent}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("export")
    parser.add_argument("--examples", type=int, default=3, help="how many of each kind of miss to print")
    arguments = parser.parse_args()

    with open(arguments.export, encoding="utf-8") as file:
        examples = [json.loads(line) for line in file if line.strip()]
    # The inference profile goes out in the same file and has a reader of its own (`read_profile.py`).
    examples = [example for example in examples if example.get("scope") != "inference"]
    print_problems([example for example in examples if example.get("scope") == "problem"])
    sentences = [example for example in examples if example.get("scope") == "sentence"]
    steps = [step for example in examples for step in example.get("steps") or []]
    print(f"{len(sentences)} sentences, {len(examples) - len(sentences)} events without a sentence, {len(steps)} steps")
    if not steps:
        print("No steps: this export was written before 0.4.0, so only outcomes are known.")

    accepted = collections.Counter(change["how"] for example in examples for change in example["accepted"])
    rejected = collections.Counter(change["how"] for example in examples for change in example["rejected"])
    print("\nFixes kept:     ", dict(accepted))
    print("Fixes turned down:", dict(rejected))

    strips = [step for step in steps if step["kind"] == "strip"]
    typing = [step for step in strips if step.get("lettersTyped", 0) >= 1]
    picked = [step for step in strips if "pickedSlot" in step]
    print("\nWord strip")
    print("  word was first when you finished it:   ", share(sum(step.get("rank") == 0 for step in strips), len(strips)))
    print("  ... with at least one letter typed:    ", share(sum(step.get("rank") == 0 for step in typing), len(typing)))
    # `rank` reads only the last strip drawn for a word, which is usually the one for the complete
    # word and does not list it; `listedAt` (0.4.4 on) says a strip at some letter did. A word
    # counts as never listed only when neither says so, or this line blames the strip for words
    # it showed.
    was_listed = lambda step: "rank" in step or "listedAt" in step  # noqa: E731
    print("  word was anywhere in the strip:        ", share(sum(was_listed(step) for step in strips), len(strips)))
    print("  word was never listed:                 ", share(sum(not was_listed(step) for step in strips), len(strips)))
    print("  picked from the strip:                 ", share(len(picked), len(strips)))
    print("  first in the strip but typed out:      ",
          share(sum(step.get("rank") == 0 and "pickedSlot" not in step for step in strips), len(strips)))
    if picked:
        print("  picks by slot:", dict(sorted(collections.Counter(step["pickedSlot"] + 1 for step in picked).items())))
    # Since 0.4.4 every strip drawn for a word is kept, so "was the word ever in the strip, and
    # from which letter" can be answered. `rank` above only looks at the last strip, which is
    # usually drawn for the complete word and never lists it.
    # Since 0.4.7 each word carries its slowest moments in milliseconds (`lag`): a key reaching
    # Cotabby, a strip appearing after its key, a read of the field. Slow reads are what make
    # the strip late and Tab unreliable in a busy chat app.
    timed = [step["lag"] for step in strips if step.get("lag")]
    memory = sorted({example["session"]["memoryGB"] for example in examples if (example.get("session") or {}).get("memoryGB")})
    if memory:
        print("  this Mac's memory:", ", ".join(f"{size} GB" for size in memory))
    if timed:
        def spread(key):
            values = sorted(lag.get(key, 0) for lag in timed)
            return f"median {values[len(values) // 2]} ms, 9 in 10 within {values[int(len(values) * 0.9)]} ms, slowest {values[-1]} ms"
        print(f"  speed, per word ({len(timed)} words with timing):")
        print("    a key waited before Cotabby heard it: ", spread("key"))
        print("    strip appeared after its key:         ", spread("strip"))
        print("    one read of the field took:           ", spread("read"))
        print("    one pass of the strip's model took:   ", spread("model"))
        print("    words with a read of 30 ms or more:   ", share(sum(lag.get("read", 0) >= 30 for lag in timed), len(timed)))
        # `missed` is a count, not a duration: reads the app in front did not answer within
        # 50 ms. Before 0.4.7 each one took the strip down, and Tab then went to the app.
        print("    words with a read the app left unanswered:", share(sum(lag.get("missed", 0) > 0 for lag in timed), len(timed)))
    drawn = [step for step in strips if step.get("draws")]
    if drawn:
        listed = [step for step in drawn if "listedAt" in step]
        print(f"  with every strip recorded ({len(drawn)} words):")
        print("    word stood in a strip at some letter: ", share(len(listed), len(drawn)))
        print("    ... first, when it first appeared:    ", share(sum(step.get("listedSlot") == 0 for step in listed), len(drawn)))
        print("    ... before any letter was typed:      ", share(sum(step["listedAt"] == 0 for step in listed), len(drawn)))
        print("    listed and still typed out:           ",
              share(sum("pickedSlot" not in step for step in listed), len(listed)))
        by_letters = collections.Counter(min(step["listedAt"], 6) for step in listed)
        print("    letters typed when it first appeared: ", dict(sorted(by_letters.items())), "(6 means six or more)")
    missed = [step for step in typing if not was_listed(step) and len(step["word"]) >= 5]
    for step in missed[:arguments.examples]:
        print(f"    not listed: {step['word']!r} after {step.get('lettersTyped')} letters, shown {step.get('shownLast')}")

    decisions = collections.Counter(step.get("how") for step in steps if step["kind"] == "decision")
    outcomes = collections.Counter(step.get("how") for step in steps if step["kind"] == "outcome")
    print("\nSpelling engine decisions:", dict(decisions))
    print("What became of them:      ", dict(outcomes))
    kept, undone = outcomes.get("autoFixKept", 0), outcomes.get("autoFixUndone", 0)
    replaced = outcomes.get("autoFixReplaced", 0)
    print("  fixes made without asking that you kept:", share(kept, kept + undone + replaced))
    print(f"  ... undone {undone}, changed into another word {replaced} (recorded since 0.4.4)")
    # A word the engine only offered a fix for, which you then took: sure enough to have been fixed?
    for example in examples:
        timeline = example.get("steps") or []
        for index, step in enumerate(timeline):
            later = [other for other in timeline[index + 1:] if other["kind"] == "outcome" and other.get("word") == step.get("word")]
            if step["kind"] == "decision" and step.get("how") == "fixed" and later and later[0].get("how") == "autoFixUndone":
                print(f"    undone: {step['word']!r} -> {step['candidates'][:1]} (confidence {step.get('confidence')})")

    # Recorded since 0.4.22: where your own history stood for a slip when it was decided, and
    # whether the word was still being typed.
    judged = [step for step in steps if step["kind"] == "decision"]
    with_habit = [step for step in judged if step.get("habit")]
    if with_habit:
        print("  decisions on a slip you had fixed before, by where your history stood (fixed / all):")
        for state in ("settled", "lifetime", "leads", "split"):
            of_state = [step for step in with_habit if step["habit"] == state]
            if of_state:
                print(f"    {state:9}", share(sum(step.get("how") == "fixed" for step in of_state), len(of_state)))
    mid_word = [step for step in judged if step.get("midWord")]
    if mid_word:
        print("  decisions made inside a word:", share(len(mid_word), len(judged)),
              "of them fixes:", sum(step.get("how") == "fixed" for step in mid_word))

    # Recorded since 0.4.22: how Cotabby's own typing went. An edit is a pick, a fix or a repair.
    edits = [step for step in steps if step["kind"] == "edit"]
    if edits:
        print("\nEdits Cotabby typed, checked against the field afterwards")
        # Since 0.4.28 a pick that sent no Backspace is `pickAdded` / `pickFromKeysAdded`.
        for what in ("pick", "pickAdded", "pickFromKeys", "pickFromKeysAdded", "fix", "repair"):
            results = collections.Counter(step.get("how") for step in edits if step.get("what") == what)
            if results:
                print(f"  {what:17}", dict(results))
        left = [step for step in edits if step.get("how") in ("repaired", "leftover")]
        if left:
            print("  letters left in front of the word, by app:",
                  dict(collections.Counter(example.get("app", "?") for example in examples for step in example.get("steps") or []
                                           if step["kind"] == "edit" and step.get("how") in ("repaired", "leftover"))))
            waits = sorted(step.get("after", 0) for step in left)
            print(f"  ... noticed after (ms): median {waits[len(waits) // 2]}, longest {waits[-1]}")
    # Recorded since 0.4.23: by which route each fix was typed. `atKey` is the one an app's own
    # autocorrect cannot get in front of, so the share per app says where that still can happen.
    routes = [(example.get("app", "?"), step.get("how")) for example in examples for step in example.get("steps") or []
              if step["kind"] == "fixRoute"]
    if routes:
        print("Fixes typed, by route:", dict(collections.Counter(how for _, how in routes)))
        for app in sorted({app for app, _ in routes}):
            of_app = [how for name, how in routes if name == app]
            print(f"  {app}: at the key", share(of_app.count("atKey"), len(of_app)))
    for kind, title in (("pickMiss", "Picks that typed nothing, by reason"), ("fixMiss", "Fixes decided and not typed, by reason"),
                        ("myWords", "My Words offers"), ("noStrip", "Words finished with no strip drawn, by the last reason it was taken down"),
                        ("pickTop", "Tabs that typed the first word for letters typed since the strip was drawn"), ("tap", "Keyboard taps switched off by macOS, and typing holds that ran full length (holdOverdue)")):
        # The spelling bar writes its misses as pickMiss too (`what`: `bar`). They are shown on
        # their own line, so the strip's line agrees with the strip's ratio below.
        of_bar = lambda step: kind == "pickMiss" and step.get("what") == "bar"  # noqa: E731
        counted = collections.Counter(step.get("how") for step in steps if step["kind"] == kind and not of_bar(step))
        if counted:
            print(f"{title}: {dict(counted)}")
        bar = collections.Counter(step.get("how") for step in steps if step["kind"] == kind and of_bar(step))
        if bar:
            print(f"Spelling-bar picks that typed nothing, by reason: {dict(bar)}")
    taps = collections.Counter(step.get("what") for step in steps if step["kind"] == "tap" and step.get("what"))
    if taps:
        print("  which tap went off (observer: keys unheard, accept: Tab and arrows go to the app):", dict(taps))
    if edits:
        picks = sum(str(step.get("what", "")).startswith("pick") for step in edits)
        # The spelling bar writes its misses as pickMiss too (`what`: `bar`) and no note for a
        # pick that typed, so counting them here made the strip look worse than it is.
        misses = sum(step["kind"] == "pickMiss" and step.get("what") != "bar" for step in steps)
        print("  word-strip picks asked for that typed a word:", share(picks, picks + misses))

    changes = [change for step in steps if step["kind"] == "sentencePass" for change in step.get("changes") or []]
    actions = collections.Counter(change["action"] for change in changes)
    print("\nSentence model, per word it would change:", dict(actions))
    for action in ("fixed", "asked", "left"):
        values = sorted(change["probability"] for change in changes if change["action"] == action)
        if values:
            print(f"  {action}: median probability {values[len(values) // 2]:.2f}, lowest {values[0]:.2f}, highest {values[-1]:.2f}")
    fixes = collections.Counter(step.get("how") for step in steps if step["kind"] == "sentenceFix")
    print("  sentence fixes kept and undone:", dict(fixes))
    for change in [change for change in changes if change["action"] == "left"][:arguments.examples]:
        print(f"    left alone: {change['typed']!r} -> {change['written']!r} at {change['probability']:.2f}")

    two_word_preview(sentences)


def two_word_preview(sentences):
    """The two-word preview's silent trial (0.4.30): after each finished word the record holds the
    word the preview would have shown next to it. Judged against the word typed next in the same
    sentence. Only words that were the Tab word count (picked from the first slot, or first in the
    strip when finished): the preview sits after the word Tab types and nowhere else.
    """
    def words_before(step):
        return len(re.findall(r"[A-Za-z0-9'’]+", step.get("before") or ""))

    offers = []
    for sentence in sentences:
        strips = [step for step in sentence.get("steps") or [] if step["kind"] == "strip"]
        by_place = {words_before(step): step for step in strips}
        for step in strips:
            preview = step.get("preview")
            if not preview or not (step.get("pickedSlot") == 0 or step.get("rank") == 0 or step.get("listedSlot") == 0):
                continue
            following = by_place.get(words_before(step) + 1)
            if following is None:
                outcome = "left"
            else:
                outcome = "right" if following["word"].lower() == preview["word"] else "wrong"
            already = following is not None and (following.get("shownFirst") or [""])[0].lower() == preview["word"]
            offers.append((preview, outcome, already))
    print("\nTwo-word preview, silent trial")
    words = sum(1 for sentence in sentences for step in sentence.get("steps") or [] if step["kind"] == "strip")
    judged = [offer for offer in offers if offer[1] != "left"]
    if not judged:
        print("  nothing recorded yet (written from 0.4.30, with the training record on)")
        return
    right = sum(offer[1] == "right" for offer in judged)
    print(f"  offers after the Tab word, with a next word to judge by: {len(judged)} ({100 * len(judged) / words:.1f} per 100 words)")
    print("  right:", share(right, len(judged)))
    print("  ... the strip after the space already led with it:", share(sum(offer[2] for offer in judged if offer[1] == "right"), right))
    print("  right / offers per 100 words, by the least share and own count shown:")
    print("    share \\ own" + "".join(f"{k:>14}" for k in (0, 1, 2, 3, 5)))
    for least in (0.2, 0.3, 0.4, 0.5, 0.6, 0.7):
        cells = []
        for k in (0, 1, 2, 3, 5):
            kept = [offer for offer in judged if offer[0]["share"] >= least and offer[0]["own"] >= k
                    and (k == 0 or offer[0].get("spread", 0) >= 2)]
            hits = sum(offer[1] == "right" for offer in kept)
            cells.append(f"{100 * hits / len(kept):5.0f}% /{100 * len(kept) / words:5.1f}" if kept else f"{'-':>13}")
        print(f"    {least:>10.1f}" + "".join(f"{cell:>14}" for cell in cells))


if __name__ == "__main__":
    main()
