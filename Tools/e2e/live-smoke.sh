#!/bin/bash
# Live end-to-end smoke test against the INSTALLED "Cotabby Dev". Relaunches it with debug logs,
# types into the dedicated test host (Tools/e2e/TestHost: one text view, macOS autocorrect off on
# that view only, nothing saved) with real key events, then checks the text and the app's pipeline
# logs. The keys are posted by Cotabby Dev itself (E2EKeyDriver, on only for this run and only while
# the test host is the frontmost app), so whatever runs this script needs no Accessibility grant.
# Ends with the measured time from the key that finished a misspelled word to its fix. It never touches your own apps, documents, or macOS settings. Takes keyboard focus
# for about two minutes. The writer's correction history and the Low Power setting are restored.
#   E2E_FORCE_GENERATION=1  run ghost text even in Low Power Mode (to test the model path on battery)
#   E2E_ONLY=review         repeat only the review-card scenario
#   E2E_ONLY=insert         a word typed in front of another with no space: the strip, the bar, a second Tab
#   E2E_ONLY=model          the sentence model's cases only
#   E2E_ONLY=tense          the word strip's verb forms (needs the language model and the CLI)
#   E2E_ONLY=fieldprobe     who types into the one-line field on Tab: this build, or something else
#   E2E_PAUSE_OTHER=1       quit the released Cotabby app for the run and start it again after
#   E2E_ONLY=toggle         the on/off shortcut only
#   E2E_ONLY=training       the opt-in training record (switched on for this run only)
#   E2E_ONLY=settings       picture of Settings at one setting (E2E_SETTING=<id> E2E_SHOT=<file.png>,
#                           E2E_SETTINGS_HEIGHT=<points> makes the window that tall for a long pane)
#   E2E_ONLY=flow           typing on past a sentence the model fixes (E2E_PACE=<ms per key>)
#   E2E_ONLY=shot           screenshot of the word strip with the highlight moved (E2E_SHOT=<file.png>)
#   E2E_ONLY=speed          only time fixes: misspelled words typed at E2E_PACE ms per key (default 45)
#   E2E_ONLY=tornread       Backspace through long lines and count torn reads of the field (E2E_ROUNDS, default 4)
#   E2E_ONLY=steady         the strip in a slow app, after a hyphen or slash, left alone, and in a field that changes its frame
#   E2E_ONLY=barkeys        the keys that pick from the spelling bar, and that the app does not get them too
#   E2E_ONLY=pause          an offer typed past comes back on a pause, and the feedback note
#   E2E_ONLY=autocorrect    slips typed into a view that has an autocorrect of its own, switched on
#   E2E_ONLY=busy           Tab on the strip in an app that answers Accessibility slowly (E2E_ROUNDS, default 12;
#                           E2E_SLOW_MS per query, default 30, about 100 ms per read of the field): counts Tabs
#                           that reached the app and reports strip timing; then the same in an app that now
#                           and then does not answer a read in time at all (E2E_STALL_MS, default 90, once
#                           every E2E_STALL_EVERY_MS, default 400)
set -uo pipefail
DOMAIN=com.jacobfu.tabby.dev
# Synthesized keys go nowhere on a locked screen; every check would fail as empty text. Checked at
# the start and before each case, since the screen can lock mid-run.
screen_locked() {
  ioreg -n Root -d1 -a | grep -A1 CGSSessionScreenIsLocked | grep -q "<true/>"
}
if screen_locked; then echo "SKIP  screen is locked; unlock it and run again"; exit 2; fi
# The released Cotabby is a second typing assistant: its ghost text takes Tab and types words into
# the test window, which reads as this build typing something it must not. E2E_PAUSE_OTHER=1 quits
# it for the run and starts it again afterwards; without that the run goes on with a warning.
OTHER_COTABBY=0
# The repository the suite belongs to. Set by a runner that executes a copy of this script from
# somewhere else (Tools/e2e/run-when-idle.sh), so the tool still finds the app's resources.
REPO_ROOT="${COTABBY_REPO:-$(cd "$(dirname "$0")/../.." && pwd)}"
HOST_APP=$("$(dirname "$0")/build-host.sh")
HOST=CotabbyE2EHost
HOST_FILES="$HOME/Library/Caches/CotabbyE2E"
KEYS="$HOST_FILES/keys.txt"
# One run at a time. A second run started while the first was midway took its snapshot of "the
# writer's history" from what the first had taught so far, and put that back at its own end,
# for good. The lock is a file with the running suite's process number; one left by a run that
# is gone is taken over.
mkdir -p "$HOST_FILES"
LOCK="$HOST_FILES/run.lock"
other_run=$(cat "$LOCK" 2>/dev/null)
# A process with that number that is not the suite is a number handed out again after a run was
# killed: taken for a run, it kept every later run from starting, the clean-up below with it.
if [ -n "$other_run" ] && [ "$other_run" != "$$" ] && ps -p "$other_run" -o command= 2>/dev/null | grep -q 'live-smoke.sh'; then
  echo "SKIP  another run of the suite is in progress (process $other_run)"; exit 2
fi
echo $$ > "$LOCK"
trap ': > "$LOCK"' EXIT
: > "$KEYS"; : > "$KEYS.ack"

PHRASES="$HOME/Library/Application Support/Cotabby/personal_phrases.json"
JOURNAL="$HOME/Library/Application Support/Cotabby/correction-journal.jsonl"
TRAINING="$HOME/Library/Application Support/Cotabby/training-log.jsonl"
# The writer's learned words too: a test that keeps a misspelling (`teh`, `Tyoda`) teaches it as one
# of their own words, and it stayed in their file after the run.
WORDS="$HOME/Library/Application Support/Cotabby/personal_words.json"
# What a run changes is saved here before it changes anything, and not in a temporary folder:
# a run that is killed outright (SIGKILL, power) never runs its exit handler, and the next run
# finds this folder and knows a restore is owed. Stopped any other way the handler runs.
SNAPSHOT_DIR="$HOST_FILES/snapshot"
SNAPSHOT="$SNAPSHOT_DIR/prefs"
# The switches a run sets for itself. Kept apart from what the app learns: after a killed run
# these are put back from the old snapshot whatever its age, and what the app has learned is
# not (the writer may have typed for days since; what the run taught is taken out by name).
SWITCHES="cotabbyLowPowerModeAutoDisableEnabled cotabbyGloballyEnabled cotabbyTrainingLogEnabled cotabbySentenceCheckEnabled cotabbyLighterDefaultsApplied"
restore_keys() { # the keys to put back from the snapshot
  local key
  for key in "$@"; do
    defaults delete "$DOMAIN" "$key" 2>/dev/null
    /usr/libexec/PlistBuddy -x -c "Print :$key" "$SNAPSHOT" > "$SNAPSHOT.$key" 2>/dev/null \
      && defaults write "$DOMAIN" "$key" "$(sed -n '/<plist/,/<\/plist>/p' "$SNAPSHOT.$key")"
  done
}
# A file the snapshot has is copied back. One it has not is moved away only where the snapshot
# says the writer had none (`.absent`): a copy that failed (this disk runs full) used to read as
# "there was no such file", and the writer's own words went to the Trash at the end of the run.
restore_file() { # live, snapshot; fails when the copy back did not come out whole
  if [ -f "$2" ]; then cp "$2" "$1" && cmp -s "$2" "$1"
  elif [ -f "$2.absent" ] && [ -f "$1" ]; then mv "$1" "$HOME/.Trash/$(basename "$1")-e2e-$(date +%s)"; fi
}
snapshot_file() { # live, snapshot
  if [ ! -f "$1" ]; then : > "$2.absent"; return; fi
  if ! cp "$1" "$2" || ! cmp -s "$1" "$2"; then
    echo "SKIP  the writer's files could not be copied aside (is the disk full?): nothing was changed"
    set_snapshot_aside; exit 2
  fi
}
# The whole of the app's preferences as the snapshot has them, not a list of keys: the list was
# always one key behind what the app writes (the last outcomes of a slip, the corrections of My
# Words), and what a run taught under such a key stayed. An import adds and replaces and takes
# nothing away, so what the run wrote under keys the snapshot does not have is deleted key by
# key afterwards. The domain is never emptied first: a run stopped between an emptying and the
# import would have left the writer with no settings at all.
restore_prefs() {
  plutil -lint "$SNAPSHOT" >/dev/null 2>&1 || return 1
  defaults import "$DOMAIN" "$SNAPSHOT" || return 1
  python3 -I - "$DOMAIN" "$SNAPSHOT" <<'PY'
import plistlib, subprocess, sys
domain, snapshot = sys.argv[1], sys.argv[2]
kept = plistlib.load(open(snapshot, "rb"))
exported = subprocess.run(["defaults", "export", domain, "-"], capture_output=True).stdout
for key in (plistlib.loads(exported) if exported else {}):
    if key not in kept:
        subprocess.run(["defaults", "delete", domain, key])
PY
}
restore_all() { # the preferences and the four files; 0 only when every one of them was put back
  local failed=0
  restore_prefs || failed=1
  restore_file "$PHRASES" "$SNAPSHOT.phrases" || failed=1
  restore_file "$WORDS" "$SNAPSHOT.words" || failed=1
  restore_file "$JOURNAL" "$SNAPSHOT.journal" || failed=1
  restore_file "$TRAINING" "$SNAPSHOT.training" || failed=1
  return $failed
}
# Out of the next run's way once what it holds has been put back. Not into the Trash alone: if
# that move fails, a run that ended well would look killed to the next one.
set_snapshot_aside() {
  [ -d "$SNAPSHOT_DIR" ] || return 0
  mv "$SNAPSHOT_DIR" "$HOME/.Trash/cotabby-e2e-snapshot-$(date +%s)-$$" 2>/dev/null \
    || mv "$SNAPSHOT_DIR" "$HOST_FILES/snapshot-done-$(date +%s)-$$"
}
KILLED=0
if [ -f "$SNAPSHOT" ]; then
  KILLED=1
  other_was_running=0; [ -f "$SNAPSHOT_DIR/other-cotabby-was-running" ] && other_was_running=1
  pkill -f "Cotabby Dev.app/Contents/MacOS"; sleep 1.5
  if [ -n "$(find "$SNAPSHOT" -mmin -180 2>/dev/null)" ]; then
    # The suite holds the keyboard while it runs, so in the little time since, the writer has
    # taught the app next to nothing: everything goes back as the killed run found it.
    echo "INFO  a run was killed a short while ago: the writer's words and settings are put back as it found them"
    # Not put back in full: the snapshot stays for the next try, and this run must not go on
    # to take a new one over it, which would make the killed run's changes the writer's own.
    if restore_all; then set_snapshot_aside
    else
      echo "SKIP  what the killed run changed could not be put back in full; the snapshot is kept in $SNAPSHOT_DIR"
      open "/Applications/Cotabby Dev.app"; exit 2
    fi
  else
    echo "INFO  a past run was killed before it put the writer's switches back: they are put back first"
    # shellcheck disable=SC2086
    restore_keys $SWITCHES
    # With the record switched off before that run, everything in the live file is the run's
    # own typing and whatever was recorded since without the writer having asked for it.
    if [ "$(/usr/libexec/PlistBuddy -c 'Print :cotabbyTrainingLogEnabled' "$SNAPSHOT" 2>/dev/null)" != true ]; then
      restore_file "$TRAINING" "$SNAPSHOT.training"
    fi
    set_snapshot_aside
  fi
  if [ "$other_was_running" = 1 ] && ! pgrep -x Cotabby >/dev/null; then open -g -j /Applications/Cotabby.app; fi
  open "/Applications/Cotabby Dev.app"; sleep 2
fi

# A killed run also leaves what it taught: its slips as words of the writer's (`teh`), as fixes
# "the writer undid" (`teh`, `becuase`), as corrections they made by hand (`monkee`). The app
# then rightly leaves those words alone, for the writer and for every later run, whose first
# cases fail with nothing in the code to find. They are taken out before the snapshot is made,
# with the app stopped so it does not write them back. Only words this suite types and nobody
# keeps on purpose, and only the kinds of entry the suite makes: a fix of `teh` the writer
# kept is theirs and stays.
leftovers_of_a_killed_run() { # check | drop
  python3 -I - "$1" "$HOME/Library/Application Support/Cotabby" "$DOMAIN" <<'PY'
import json, os, plistlib, subprocess, sys
mode, folder, domain = sys.argv[1], sys.argv[2], sys.argv[3]
slips = {"teh", "becuase", "monkee", "zorvex", "kubernets", "kubernetis", "tyoda", "corola", "massachusets"}
found = False

def write(path, text):
    with open(path + ".new", "w") as out:
        out.write(text)
    os.replace(path + ".new", path)

words = os.path.join(folder, "personal_words.json")
if os.path.exists(words):
    kept = json.load(open(words))
    if isinstance(kept, dict) and any(word.lower() in slips for word in kept):
        found = True
        if mode == "drop":
            write(words, json.dumps({word: count for word, count in kept.items() if word.lower() not in slips}))

journal = os.path.join(folder, "correction-journal.jsonl")
if os.path.exists(journal):
    lines = open(journal).read().splitlines(keepends=True)
    def is_leftover(line):
        try:
            entry = json.loads(line)
        except ValueError:
            return False
        return entry.get("kind") in ("autoFixUndone", "selfCorrected") and str(entry.get("typed", "")).lower() in slips
    if any(is_leftover(line) for line in lines):
        found = True
        if mode == "drop":
            write(journal, "".join(line for line in lines if not is_leftover(line)))

exported = subprocess.run(["defaults", "export", domain, "-"], capture_output=True).stdout
prefs = plistlib.loads(exported) if exported else {}
standing = prefs.get("cotabbyKeptWords", [])
# The last outcomes of a slip, with "" for a fix that was not kept: an undone test fix sends
# the slip back to asking. Only a list with that mark in it is the suite's doing.
recent = prefs.get("cotabbyRecentCorrections", {})
undone = [slip for slip, outcomes in recent.items() if slip.lower() in slips and "" in outcomes]
if undone or any(word.lower() in slips for word in standing):
    found = True
    if mode == "drop":
        prefs["cotabbyKeptWords"] = [word for word in standing if word.lower() not in slips]
        prefs["cotabbyRecentCorrections"] = {slip: outcomes for slip, outcomes in recent.items() if slip not in undone}
        # Through `defaults`, which is how the app's own copy of these is kept in step.
        subprocess.run(["defaults", "import", domain, "-"], input=plistlib.dumps(prefs))
sys.exit(3 if found and mode == "check" else 0)
PY
}
# Only after a killed run (or when asked: E2E_CLEAN_LEFTOVERS=1). A run that ended well put
# the files back itself, and the record cannot tell a slip the suite typed from the same slip
# typed by the writer: looked for on every start, their own corrections of `teh` went too.
leftovers=0
if [ "$KILLED" = 1 ] || [ "${E2E_CLEAN_LEFTOVERS:-0}" = 1 ]; then leftovers_of_a_killed_run check; leftovers=$?; fi
if [ "$leftovers" -eq 3 ]; then
  echo "INFO  a past run was cut short: what it taught is taken out of the writer's words"
  trap ': > "$LOCK"; open "/Applications/Cotabby Dev.app"' EXIT
  pkill -f "Cotabby Dev.app/Contents/MacOS"; sleep 1.5
  leftovers_of_a_killed_run drop
  open "/Applications/Cotabby Dev.app"; sleep 2
  trap ': > "$LOCK"' EXIT
fi

# The test picks and keeps words like a writer would; snapshot the writer's history and restore it
# afterwards so a test run never teaches Cotabby anything.
if [ -f "$SNAPSHOT" ]; then
  echo "SKIP  a snapshot from an earlier run is still kept in $SNAPSHOT_DIR; it is not written over"; exit 2
fi
mkdir -p "$SNAPSHOT_DIR"
if ! defaults export "$DOMAIN" "$SNAPSHOT" || ! plutil -lint "$SNAPSHOT" >/dev/null 2>&1; then
  echo "SKIP  the app's preferences could not be copied aside (is the disk full?): nothing was changed"
  set_snapshot_aside; exit 2
fi
snapshot_file "$WORDS" "$SNAPSHOT.words"
snapshot_file "$PHRASES" "$SNAPSHOT.phrases"
snapshot_file "$JOURNAL" "$SNAPSHOT.journal"
snapshot_file "$TRAINING" "$SNAPSHOT.training"
# The app learns while it runs, so the writer's files are restored with the app stopped, then it is
# relaunched; relaunching first would reload (and later re-save) what the test taught it.
restore_history() {
  pkill -f "Cotabby Dev.app/Contents/MacOS"; sleep 1.5
  # The snapshot is only set aside once it has been put back: kept, the next run finds it and
  # finishes the job.
  if restore_all; then set_snapshot_aside
  else echo "INFO  the app's preferences could not be put back; the snapshot is kept in $SNAPSHOT_DIR for the next run"; fi
  open "/Applications/Cotabby Dev.app"
  if [ "$OTHER_COTABBY" = 1 ] && ! pgrep -x Cotabby >/dev/null; then open -g -j /Applications/Cotabby.app; fi
}
# Armed before anything of the writer's is changed: a run stopped during the launch below used to
# leave the app in test mode, the training switch on and the released Cotabby quit, because the
# clean-up was only set up after the launch.
STREAM=""
# A second signal used to end the clean-up halfway (stop pressed twice): once it has begun it
# is not interrupted.
trap 'trap "" TERM INT HUP; [ -n "$STREAM" ] && kill "$STREAM" 2>/dev/null; pkill -x "$HOST" 2>/dev/null; restore_history; : > "$LOCK"' EXIT
if pgrep -x Cotabby >/dev/null; then
  if [ "${E2E_PAUSE_OTHER:-0}" = 1 ]; then
    OTHER_COTABBY=1; touch "$SNAPSHOT_DIR/other-cotabby-was-running"; pkill -x Cotabby; sleep 1
  else
    echo "WARN  the released Cotabby app is also running and may type into the test window (E2E_PAUSE_OTHER=1 pauses it for the run)"
  fi
fi
pkill -f "Cotabby Dev.app/Contents/MacOS"; sleep 1
# The training record is opt-in; the test switches it on for its own run only (the writer's switch
# and file are restored afterwards) and starts from an empty file so it checks only what it typed.
if [ "${E2E_ONLY:-}" = training ]; then
  defaults write "$DOMAIN" cotabbyTrainingLogEnabled -bool true
  [ -f "$TRAINING" ] && mv "$TRAINING" "$HOME/.Trash/training-log-e2e-$(date +%s).jsonl"
fi
if [ "${E2E_FORCE_GENERATION:-0}" = 1 ]; then defaults write "$DOMAIN" cotabbyLowPowerModeAutoDisableEnabled -bool false; fi
# The second look at sentences is off unless the writer turns it on (0.4.7). The suite tests it,
# so it is on for this run (E2E_SENTENCE_CHECK=0 runs with it off, as shipped); the writer's own
# setting is put back afterwards. The one-time switch to the lighter defaults is marked as done
# first, or the app would switch the check off again as it starts.
defaults write "$DOMAIN" cotabbyLighterDefaultsApplied -bool true
if [ "${E2E_SENTENCE_CHECK:-1}" = 1 ]; then defaults write "$DOMAIN" cotabbySentenceCheckEnabled -bool true
else defaults write "$DOMAIN" cotabbySentenceCheckEnabled -bool false; fi
LOG=$(mktemp -t cotabby-e2e)
log stream --level debug --predicate 'process == "Cotabby Dev" && subsystem BEGINSWITH "com.cotabby"' --style compact > "$LOG" 2>&1 &
STREAM=$!
sleep 0.6
if [ "${E2E_ONLY:-}" = speed ] || [ -n "${E2E_NO_OVERLAY:-}" ]; then
  # Timing run (E2E_NO_OVERLAY=1 gives any other mode the same launch): the debug flag also draws a developer overlay on every keystroke, which costs more
  # main-thread time than the whole spelling pipeline. Trace logging alone gives the timeline.
  open --env COTABBY_LOG_LEVEL=trace "/Applications/Cotabby Dev.app" --args -cotabby-e2e-commands "$KEYS"
else
  open ${E2E_APP_ENV:+--env "$E2E_APP_ENV"} "/Applications/Cotabby Dev.app" --args -cotabby-debug true -cotabby-e2e-commands "$KEYS"
fi
pkill -x "$HOST" 2>/dev/null
open -n "$HOST_APP"
# Ready when the app says its services are up and both language models have loaded, or after 14 s
# (what this used to wait every time; a Mac without those models never logs the lines). With the
# models already in the file cache this is three or four seconds.
ready_waited=0
while [ $ready_waited -lt 140 ]; do
  if grep -q "All services started" "$LOG" && grep -q "Sentence model: loaded" "$LOG" \
    && grep -Eq "Word language model: loaded|Word language model: no model" "$LOG"; then break; fi
  sleep 0.1; ready_waited=$((ready_waited + 1))
done
sleep 1.0

pass=0; fail=0
host_command() { echo "$1" >> "$HOST_FILES/host-commands.txt"; sleep 0.1; }
# Brings the test host to the front and waits until macOS reports it there (the key driver refuses
# to type into anything else).
focus_doc() {
  local tries=0
  open "$HOST_APP"
  while [ $tries -lt 40 ] && ! lsappinfo info -only bundleid "$(lsappinfo front)" | grep -q "com.cotabby.e2e-host"; do
    sleep 0.1; tries=$((tries + 1))
    if [ $((tries % 10)) -eq 0 ]; then open "$HOST_APP"; fi
  done
  sleep 0.15
}
doc() { cat "$HOST_FILES/doc.txt"; }
# Hands one command to the key driver inside Cotabby Dev and waits for its answer. The driver
# refuses to type unless the test host is in front, so a person using the Mac is never typed over.
send() {
  local before; before=$(wc -l < "$KEYS.ack")
  printf '%s\n' "$1" >> "$KEYS"
  local waited=0
  while [ "$(wc -l < "$KEYS.ack")" -le "$before" ]; do
    sleep 0.02; waited=$((waited + 1))
    if [ $waited -gt 1500 ]; then echo "SKIP  the key driver did not answer (is this build of Cotabby Dev running?)"; exit 2; fi
  done
  if tail -n 1 "$KEYS.ack" | grep -q "^refused"; then
    echo "SKIP  another app came to the front ($(tail -n 1 "$KEYS.ack")) after $pass passed, $fail failed"; exit 2
  fi
}
# Clears the field the way a person would (Select All, Delete), so Cotabby sees real keystrokes.
clear_doc() {
  if screen_locked; then echo "SKIP  screen locked mid-run after $pass passed, $fail failed"; exit 2; fi
  focus_doc
  host_command focus-text
  send "$(printf 'key\t0\tcmd')"; send "$(printf 'key\t51')"
  sleep 1.2
}
# Types word by word with a short pause after each space, like a person, so per-word features
# (capitalization, word-level fixes) get a chance to run at every boundary.
type_text() {
  local rest="$1" word
  while [ -n "$rest" ]; do
    if screen_locked; then echo "SKIP  screen locked mid-run after $pass passed, $fail failed"; exit 2; fi
    if [[ "$rest" == *" "* ]]; then word="${rest%% *} "; rest="${rest#* }"; else word="$rest"; rest=""; fi
    send "$(printf 'type\t%s' "$word")"
    sleep 0.35
  done
}
press() { send "$(printf 'key\t%s' "$1")"; }
press_option() { send "$(printf 'key\t%s\toption' "$1")"; }
check() { # name expected actual
  if [ "$2" = "$3" ]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1: expected [$2] got [$3]"; fail=$((fail+1)); fi
}
# How many Tabs, Returns and Option+digits the test window was given so far. A key that picks a word
# must not be among them; the text cannot show it, because the pick takes the key's tab or line
# break out again together with the word.
picking_keys_received() { cat "$HOST_FILES/received.txt" 2>/dev/null | wc -l | tr -d ' '; }
# Every key that picks from the spelling bar is Cotabby's alone.
bar_key_cases() {
  local received
  clear_doc; type_text "I will meat "; sleep 1.2
  received=$(picking_keys_received); press 48; sleep 1.2
  check "bar: Tab types the fix" "I will meet " "$(doc)"
  check "bar: that Tab is kept from the app" "$received" "$(picking_keys_received)"
  # Slot 2 is the fix; slot 1 is the word as typed.
  clear_doc; type_text "I will meat "; sleep 1.2
  received=$(picking_keys_received); press_option 19; sleep 1.2
  check "bar: Option+2 types the fix" "I will meet " "$(doc)"
  check "bar: that Option+2 is kept from the app" "$received" "$(picking_keys_received)"
  # Return picks once an arrow has moved the highlight. Until then it is the app's. Left first: the
  # bar opens on the fix, its last word, where Right stays. Right and then Left ended on the word as
  # typed, and the Return kept `meat` for good, so no later case was offered a fix for it.
  clear_doc; type_text "I will meat "; sleep 1.2
  press 123; sleep 0.3; press 124; sleep 0.3
  received=$(picking_keys_received); press 36; sleep 1.2
  check "bar: Left, Right, then Return types the fix" "I will meet " "$(doc)"
  check "bar: that Return is kept from the app" "$received" "$(picking_keys_received)"
  clear_doc; type_text "I will meat "; sleep 1.2
  received=$(picking_keys_received); press 36; sleep 1.2
  check "bar: Return with no arrow pressed is the app's" "$((received + 1))" "$(picking_keys_received)"
}
# An offer typed past comes back on the review card once the writer stops (PassedOffers). Typed in
# one go, so the bar of the slip has no time to be seen. Not a word another case undoes or keeps.
passed_offer_cases() {
  clear_doc; type_text "check the kuberntes pods now "; sleep 2.2
  press 48; sleep 1.2
  check "pause: Tab fixes the slip that was typed past" "Check the kubernetes pods now " "$(doc)"
  clear_doc; type_text "we have to parse the josn file now "; sleep 2.2
  press 53; sleep 0.4; type_text "and go"; sleep 0.6
  check "pause: Escape leaves the text alone and typing goes on" "We have to parse the josn file now and go" "$(doc)"
}
# The feedback note: Control+Option+F opens it, what is typed lands in it and not in the app, and
# Command+Return saves it with the text around the caret. The record is put back after the run.
problem_note_cases() {
  local before after
  clear_doc; type_text "I was writing here"; sleep 0.8
  before=$(grep -c '"event":"problem"' "$TRAINING" 2>/dev/null); before=${before:-0}
  send "$(printf 'key\t3\tctrl,option')"; sleep 1.0
  # The writer's note: no word came up in the note's own box. Cotabby helps there now, like
  # anywhere else, and Tab takes the word.
  mark
  send "$(printf 'type\t%s' "nothing came up for vocabul")"; sleep 1.0
  check "note: the strip offers words in the note's own box" "vocabulary" "$(strip_shown 1)"
  press 48; sleep 0.8
  if [ -n "${E2E_SHOT:-}" ]; then screencapture -x "$E2E_SHOT"; fi
  check "note: typing in the note leaves the app's text alone" "I was writing here" "$(doc)"
  send "$(printf 'key\t36\tcmd')"; sleep 2.5
  after=$(grep -c '"event":"problem"' "$TRAINING" 2>/dev/null); after=${after:-0}
  check "note: Command+Return saves one note" "$((before + 1))" "$after"
  check "note: with the words, the word Tab took, and the text before the caret" "Nothing came up for vocabulary|I was writing here" \
    "$(grep '"event":"problem"' "$TRAINING" 2>/dev/null | tail -n 1 | python3 -I -c 'import json,sys
line = sys.stdin.read().strip()
note = json.loads(line)["problem"] if line else {"text": "", "moment": {}}
print(note["text"] + "|" + note["moment"].get("before", ""))')"
  type_text " again"; sleep 0.6
  check "note: typing goes back to the app afterwards" "I was writing here again" "$(doc)"
}
# Waits until the log file holds what the app has written up to this moment. `log stream` hands
# lines over in batches, so a line the app wrote a second ago may not be in the file yet, and a
# check that read the file once reported a bar that was on screen as never shown. The lines are in
# order and carry their time, so once one from after this moment is there, everything before it is
# too. The app logs a read of the focused field several times a second, so the wait is short; it
# gives up after three seconds for a run where nothing is being logged.
log_settle() {
  local now waited=0
  now=$(date '+%Y-%m-%d %H:%M:%S')
  # The line before the last: the last one may still be half written.
  while [[ "$(tail -n 2 "$LOG" | head -n 1 | cut -c1-19)" < "$now" ]] && [ $waited -lt 30 ]; do
    sleep 0.1; waited=$((waited + 1))
  done
}
log_has() { log_settle; grep -q "$1" "$LOG"; }
# `log stream` owns the file offset, so markers are line counts rather than written lines.
MARK=0
mark() { MARK=$(wc -l < "$LOG"); }
since_mark() { log_settle; tail -n +"$((MARK + 1))" "$LOG"; }

# Waits until the document reads as expected, for at most the given tenths of a second. A fix lands
# within tens of milliseconds, so a fixed pause was mostly waiting; a slow Mac gets longer than the
# old pause, a fast one moves on at once.
wait_doc() { # expected text, tenths of a second to wait at most
  local tenths=0
  while [ "$(doc)" != "$1" ] && [ $tenths -lt "${2:-30}" ]; do sleep 0.1; tenths=$((tenths + 1)); done
}
case_type() { # name, text to type, expected document text
  clear_doc; mark "$1"; type_text "$2"
  # "Nothing may change" can only be shown by giving a change time to happen.
  if [ "$2" = "$3" ]; then sleep 1.5; else wait_doc "$3" 30; sleep 0.3; fi
  check "$1" "$3" "$(doc)"
}


# Next-word strip: Tab types word 1 (and predicts the next), Option+digit types that slot, and
# Return always reaches the app as a new line.
# The strip's words for a text, from the same engine and resources the app uses (the CLI). Used
# where the word does not depend on the writer (a word begun after a slash, and whether the tool is
# there at all); the key checks read the words off the strip itself (`strip_shown`).
SPELL_CLI="${COTABBY_SPELL:-$REPO_ROOT/build/DerivedData/Build/Products/Release/cotabby-spell}"
# The language model the app orders the strip with: the same choice as
# `WordLanguageModelService.defaultModelURL` (best installed ghost-text model that fits in memory,
# otherwise the sentence model's file), so the CLI below predicts what the app shows.
STRIP_LM=""
RUNTIME_MODELS="$HOME/Library/Application Support/Cotabby Dev/LlamaRuntime"
SENTENCE_MODEL_FILE="spelling-qwen3-0.6b-q8_0.gguf"
if [ -f "$RUNTIME_MODELS/gemma-4-E2B.i1-Q6_K.gguf" ] && [ "$(sysctl -n hw.memsize)" -ge $((16 * 1024 * 1024 * 1024)) ]; then
  STRIP_LM="$RUNTIME_MODELS/gemma-4-E2B.i1-Q6_K.gguf"
elif [ -f "$RUNTIME_MODELS/Qwen3.5-2B-Base.i1-Q4_K_M.gguf" ] && [ "$(sysctl -n hw.memsize)" -ge $((12 * 1024 * 1024 * 1024)) ]; then
  STRIP_LM="$RUNTIME_MODELS/Qwen3.5-2B-Base.i1-Q4_K_M.gguf"
elif [ -f "$RUNTIME_MODELS/Qwen3.5-0.8B-Base.i1-Q6_K.gguf" ]; then
  STRIP_LM="$RUNTIME_MODELS/Qwen3.5-0.8B-Base.i1-Q6_K.gguf"
elif [ -f "$HOME/Library/Application Support/Cotabby Dev/SentenceModel/$SENTENCE_MODEL_FILE" ]; then
  STRIP_LM="$HOME/Library/Application Support/Cotabby Dev/SentenceModel/$SENTENCE_MODEL_FILE"
elif [ -f "/Applications/Cotabby Dev.app/Contents/Resources/$SENTENCE_MODEL_FILE" ]; then
  STRIP_LM="/Applications/Cotabby Dev.app/Contents/Resources/$SENTENCE_MODEL_FILE"
fi
# Every text the cases below ask the tool about, fixed in advance. They are answered by ONE run of
# the tool the first time any of them is asked for: each run loads the language model, and a run
# per question cost the suite about half a minute.
STRIP_TEXTS=(
  "I would like " "Yesterday we walk" "She is still walk" "He has already finish" "Every morning she walk"
  "Last week I bou" "They were eat" "It is read/wri"
)
STRIP_CACHE=$(mktemp -d -t cotabby-strip)
strip_key() { printf '%s' "$1" | md5; }
strip_words_of() { sed -E 's/.*→ +//; s/ +\[.*//'; }
strip_line() { # text: the tool's word list for it
  local key text arguments=() index=0
  key=$(strip_key "$1")
  if [ ! -f "$STRIP_CACHE/$key" ]; then
    if [ ! -f "$STRIP_CACHE/asked" ] && printf '%s\n' "${STRIP_TEXTS[@]}" | grep -qxF -- "$1"; then
      : > "$STRIP_CACHE/asked"
      for text in "${STRIP_TEXTS[@]}"; do arguments+=(--predict "$text|"); done
      (cd "$REPO_ROOT" && "$SPELL_CLI" "${arguments[@]}" ${STRIP_LM:+--lm "$STRIP_LM"}) 2>/dev/null | grep -F "→" > "$STRIP_CACHE/all"
      for text in "${STRIP_TEXTS[@]}"; do
        index=$((index + 1))
        sed -n "${index}p" "$STRIP_CACHE/all" | strip_words_of > "$STRIP_CACHE/$(strip_key "$text")"
      done
    fi
    # A text that is only known once an earlier answer is (the word after the first pick).
    [ -f "$STRIP_CACHE/$key" ] || (cd "$REPO_ROOT" && "$SPELL_CLI" --predict "$1|" ${STRIP_LM:+--lm "$STRIP_LM"}) 2>/dev/null \
      | head -n 1 | strip_words_of > "$STRIP_CACHE/$key"
  fi
  cat "$STRIP_CACHE/$key"
}
strip_word() { # text, slot (1-based)
  strip_line "$1" | awk -F ' · ' -v slot="$2" '{ print $slot }'
}

# The words on the strip now, from the app's own trace of the last strip it drew since `mark`.
# The key checks below use these and not the tool's prediction: the strip learns the writer (their
# counted phrases, and the sentences this run typed a moment ago), and the tool knows neither, so
# its words stopped being the app's the day the strip started learning.
strip_shown() { # slot (1-based)
  since_mark | grep -F "Word strip words: " | tail -n 1 | sed -E 's/.*Word strip words: //' \
    | awk -F ' · ' -v slot="$1" '{ print $slot }'
}

predict_cases() {
  local first second third after_first
  clear_doc; mark; type_text "I would like "; sleep 1.2
  first=$(strip_shown 1)
  if [ -z "$first" ]; then
    echo "FAIL  strip: no words were shown after [I would like ]"; fail=$((fail+1)); return
  fi
  mark; press 48; sleep 1.0
  check "strip: Tab types the top word" "I would like $first " "$(doc)"
  after_first=$(strip_shown 1)
  press 48; sleep 1.0
  check "strip: Tab again builds the sentence" "I would like $first $after_first " "$(doc)"
  clear_doc; mark; type_text "I would like "; sleep 1.2
  third=$(strip_shown 3)
  press_option 20; sleep 1.0
  check "strip: Option-3 types the third word" "I would like $third " "$(doc)"
  clear_doc; type_text "Can you send me the rep"; sleep 1.2
  press 48; sleep 1.0
  check "strip: Tab completes a partial word" "Can you send me the report " "$(doc)"
  clear_doc; mark; type_text "I would like "; sleep 1.2
  second=$(strip_shown 2)
  press_option 19; sleep 1.0
  check "strip: Option-2 picks the second word" "I would like $second " "$(doc)"
  # A pick types only the rest of its word when the field already holds the word's first
  # letters, and deletes and retypes when the letters are in another case. One letter typed is
  # the commonest pick there is; a letter pressed right behind Tab must land after the word.
  clear_doc; mark; type_text "I would like t"; sleep 1.2
  first=$(strip_shown 1)
  if [ -n "$first" ]; then
    press 48; sleep 1.0
    check "strip: Tab after one typed letter completes the word" "I would like $first " "$(doc)"
  else
    echo "INFO  strip: no words were shown after one typed letter; the case is left out"
  fi
  clear_doc; type_text "Can you send me the rep"; sleep 1.2
  press 48; send "$(printf 'type\t%s' "x")"; sleep 1.0
  check "strip: a letter pressed right behind Tab lands after the word" "Can you send me the report x" "$(doc)"
  clear_doc; mark; type_text "Can you send me the REP"; sleep 1.2
  first=$(strip_shown 1)
  if [ -n "$first" ]; then
    press 48; sleep 1.0
    check "strip: Tab over letters in another case retypes the word as shown" "Can you send me the $first " "$(doc)"
  else
    echo "INFO  strip: no words were shown for letters in capitals; the case is left out"
  fi
  # Arrow keys: Right steps along the strip (the caret is at the end of the line, so it has nowhere
  # to go), Left steps back, and Return or Tab types the highlighted word.
  clear_doc; mark; type_text "I would like "; sleep 1.2
  second=$(strip_shown 2)
  press 124; sleep 0.3; press 36; sleep 1.0
  check "strip: Right then Return types the second word" "I would like $second " "$(doc)"
  clear_doc; mark; type_text "I would like "; sleep 1.2
  second=$(strip_shown 2)
  press 124; sleep 0.3; press 124; sleep 0.3; press 123; sleep 0.3; press 48; sleep 1.0
  check "strip: Right, Right, Left then Tab types the second word" "I would like $second " "$(doc)"
  # Left on the first word is the caret's: after Right and one Left the highlight is back on the
  # first word, and the next Left moves the caret in front of the space.
  clear_doc; mark; type_text "I would like "; sleep 1.2
  press 124; sleep 0.3; press 123; sleep 0.3; press 123; sleep 0.3
  send "$(printf 'type\t%s' "X")"; sleep 1.0
  check "strip: Right, Left, Left gives the caret back" "I would likeX " "$(doc)"
  # Once Right has moved the highlight the writer is choosing, and Down and Up step like Right and Left.
  clear_doc; mark; type_text "I would like "; sleep 1.2
  second=$(strip_shown 2)
  press 124; sleep 0.3; press 125; sleep 0.3; press 126; sleep 0.3; press 48; sleep 1.0
  check "strip: Right, Down, Up then Tab types the second word" "I would like $second " "$(doc)"
  # In a note the caret is seldom at the end of the whole text. With a line below, Right at the
  # end of the line still steps along the strip, and past the last word it is the caret's again.
  # (The line below is read back from the document: its first word is given a capital.)
  local below
  clear_doc; press 36; sleep 0.3; type_text "the line below"; sleep 1.0
  below=$(doc | sed -n 2p)
  send "$(printf 'key\t126\tcmd')"; sleep 1.0
  mark; type_text "I would like "; sleep 1.2
  second=$(strip_shown 2)
  press 124; sleep 0.3; press 36; sleep 1.0
  check "strip: Right then Return with a line below types the second word" "I would like $second "$'\n'"$below" "$(doc)"
  clear_doc; press 36; sleep 0.3; type_text "the line below"; sleep 1.0
  below=$(doc | sed -n 2p)
  send "$(printf 'key\t126\tcmd')"; sleep 1.0
  mark; type_text "I would like "; sleep 1.2
  local shown=0 slot
  for slot in 1 2 3 4 5; do if [ -n "$(strip_shown "$slot")" ]; then shown=$slot; fi; done
  for slot in $(seq 1 "$shown"); do press 124; sleep 0.25; done
  sleep 0.5; send "$(printf 'type\t%s' "X")"; sleep 1.0
  check "strip: Right past the last word steps the caret onto the line below" "I would like "$'\n'"X$below" "$(doc)"
  clear_doc; type_text "See you soon "; sleep 1.2
  press 36; sleep 0.6; type_text "Bye"; sleep 1.0
  check "strip: Return is always a new line" "See you soon "$'\n'"Bye" "$(doc)"
  clear_doc; type_text "See you "; sleep 1.2
  press 48; sleep 0.8; type_text "."; sleep 1.0
  check "strip: a period after a pick sits against the word" "$(printf 'See you %s. ' "$(doc | sed -E 's/^See you ([a-z]+).*/\1/')")" "$(doc)"
  clear_doc; mark; type_text "I would like "; sleep 1.2
  first=$(strip_shown 1)
  press 48; sleep 0.6; press 49; sleep 1.0
  check "strip: Space right after a pick adds no second space" "I would like $first " "$(doc)"
  clear_doc; type_text "It is necc"; sleep 1.2
  press 48; sleep 1.0
  check "strip: a misspelled start still offers the word" "It is necessary " "$(doc)"
  # One-line field: Tab keeps moving focus instead of typing a word.
  host_command focus-field; sleep 0.4
  type_text "I would like "; sleep 1.2
  press 48; sleep 1.0
  check "strip: Tab in a one-line field moves focus, types nothing" "I would like " \
    "$(cat "$HOST_FILES/field.txt")"
  host_command clear-field
}

# The words on the strip now, or nothing when the last thing the app did with the strip since
# `mark` was to take it down. `strip_shown` cannot tell: it reads the last strip that was drawn,
# also when that strip is gone.
strip_now() {
  since_mark | grep -E "Word strip (words: |hidden: )" | tail -n 1 | grep -F "Word strip words: " \
    | sed -E 's/.*Word strip words: //'
}
# Picks a fix for a slip the writer paused in, with Option and the digit of its slot, from
# whichever of the two is on screen. The strip lists near misses for letters that start no word,
# and the spelling bar is then held back: one list saying the fix, not two taking turns. So a
# slip mid-word is answered by the strip when the strip has the fix and by the bar when it has
# not, and a check that asked for one of them by name failed whenever the other one answered.
# Arguments: the word, and the slot it has in the bar (slot 1 there is the word as typed).
pick_offered() {
  local word="$1" slot="$2" digits=(18 19 20 21 23)
  if ! since_mark | grep -q "Offered [0-9]* spelling fix"; then
    slot=$(strip_now | awk -F ' · ' -v word="$word" '{ for (i = 1; i <= NF; i++) if ($i == word) print i }' | head -n 1)
  fi
  [ -n "$slot" ] && press_option "${digits[$((slot - 1))]}"
}
# How many lists offering a fix are up or were shown since `mark`: 1 when the bar came once or
# the strip holds the word, more when the bar was drawn again and again.
offers_of() {
  local bars; bars=$(since_mark | grep -c "Offered [0-9]* spelling fix")
  if [ "$bars" -gt 0 ]; then echo "$bars"; else strip_now | grep -c -w "$1"; fi
}
# Milliseconds from the last key to the strip it drew, from the app's own trace; empty when no
# strip was drawn since `mark`.
strip_delay() {
  since_mark | grep -F "Word strip shown " | tail -n 1 | sed -E 's/.*Word strip shown ([0-9.]+) ms.*/\1/'
}
quick() { # label, milliseconds (may be empty), limit
  if [ -n "$2" ] && awk -v value="$2" -v limit="$3" 'BEGIN { exit !(value < limit) }'; then
    echo "PASS  $1 ($2 ms)"; pass=$((pass+1))
  else
    echo "FAIL  $1: expected under $3 ms, got [${2:-no strip}]"; fail=$((fail+1))
  fi
}

# Tab on the strip while the app in front is busy: it publishes keys late and takes several
# milliseconds to answer each Accessibility read, as a chat app does while it draws a reply.
# Cotabby waits for those reads on the thread its key taps are served on, so keys queue up, and a
# queued key is not always handed to the listening tap before the consuming one. Tab must still
# pick the word and never reach the app. The test view types a tab character when it does, so a
# Tab that got through shows in the text.
#
# What Tab on `Can you send me the rep` left, as one word. `picked` is that sentence with one word
# for `rep` and a space and nothing else: anything else used to count as a pick too, so a doubled
# letter (`rreport `) or a word typed twice passed the check that was written to catch it.
tab_result() {
  case "$1" in *$'\t'*) echo leaked; return ;; "Can you send me the rep") echo dropped; return ;; esac
  if [[ "$1" =~ ^Can\ you\ send\ me\ the\ rep([a-z\']*)\ $ ]] && [[ "${BASH_REMATCH[1]}" != *rep* ]]; then echo picked; else echo garbled; fi
}
busy_cases() {
  local rounds="${E2E_ROUNDS:-12}" round picked=0 leaked=0 dropped=0 garbled=0 text delays
  host_command "late 150"; host_command "slow ${E2E_SLOW_MS:-30}"; sleep 0.3
  mark
  for round in $(seq 1 "$rounds"); do
    # Odd rounds press Tab straight after the last letter, even rounds after a look at the strip.
    clear_doc; type_text "Can you send me the "; sleep 0.8
    send "$(printf 'type\t%s' "rep")"
    if [ $((round % 2)) -eq 0 ]; then sleep 0.5; fi
    press 48; sleep 1.6
    text=$(doc)
    case "$(tab_result "$text")" in
      leaked) leaked=$((leaked + 1)) ;;
      dropped) dropped=$((dropped + 1)) ;;
      picked) picked=$((picked + 1)) ;;
      *) garbled=$((garbled + 1)); echo "INFO  Tab left: [$text]" ;;
    esac
  done
  delays=$(since_mark | grep -F "Word strip shown " | sed -E 's/.*Word strip shown ([0-9.]+) ms.*/\1/' | sort -n)
  echo "TIME  busy app: Tab picked the word $picked of $rounds, reached the app $leaked, did nothing $dropped"
  echo "TIME  busy app: strip shown after the key, median $(printf '%s\n' "$delays" | awk '{ v[NR] = $1 } END { if (NR) print v[int((NR + 1) / 2)] }') ms, 90% within $(printf '%s\n' "$delays" | awk '{ v[NR] = $1 } END { if (NR) print v[int(NR * 0.9 + 0.5)] }') ms ($(printf '%s\n' "$delays" | grep -c .) strips)"
  echo "TIME  busy app: keys the consuming tap saw first: $(since_mark | grep -c "reached the consuming tap first")"
  check "busy app: no Tab reached the app" "0" "$leaked"
  check "busy app: Tab picked the word every time" "$rounds" "$picked"
  check "busy app: Tab never left anything but the word" "0" "$garbled"
  # The spelling check in the same app. A finished slip is fixed from the keys, without waiting
  # for the app to show the word, so the fix must come however late the app is, must come once,
  # and the words typed straight after it must stand. The slips are typed in one go with the
  # words that follow, the way a writer who has not noticed the slip types on.
  local fixed=0 slips=0 line expected fixes
  mark
  while IFS='|' read -r line expected; do
    slips=$((slips + 1))
    # A pause after the field empties, as after a message is sent: with none, the first word
    # is typed before the slow app has reported the empty field, and its capital is missed
    # (a known gap for a word begun within a few tens of milliseconds of sending).
    clear_doc; sleep 0.5; send "$(printf 'type\t%s' "$line")"
    wait_doc "$expected" 40; sleep 0.5
    if [ "$(doc)" = "$expected" ]; then fixed=$((fixed + 1)); else echo "INFO  busy app: [$line] became [$(doc)]"; fi
  done <<'SLIPS'
they are definately on time |They are definitely on time 
we will seperate them now |We will separate them now 
it is diffrent from that |It is different from that 
I will chekc it now |I will check it now 
SLIPS
  fixes=$(since_mark | grep -F "Automatically replaced the completed misspelled word" | sed -E 's/.*word ([0-9]+) ms after the key.*/\1/' | sort -n)
  echo "TIME  busy app: slips fixed with the words after them intact: $fixed of $slips"
  echo "TIME  busy app: key to automatic fix, median $(printf '%s\n' "$fixes" | awk '{ v[NR] = $1 } END { if (NR) print v[int((NR + 1) / 2)] }') ms, slowest $(printf '%s\n' "$fixes" | tail -n 1) ms ($(printf '%s\n' "$fixes" | grep -c .) fixes)"
  check "busy app: every slip is fixed, once, and the words after it stand" "$slips" "$fixed"
  host_command "slow 0"; host_command "late 0"; sleep 0.3
}

# Slips typed into a view whose own autocorrect is on (a chat app's, a browser editor's). Two
# autocorrects on one word is where a letter was left in front of a fix (`tthe`): the app changed
# the word at the Space, and Cotabby's first Backspace took the app's change back instead of
# deleting a letter. Cotabby now keeps the Space from the app and types the fix in its place, so
# the app never sees the slip finished. Every slip must end as its fix, once, with the words
# typed after it intact, and every fix must be one Cotabby decided: with its own autocorrect on,
# the view turns `teh ` into `the ` by itself, so the text alone would read the same with Cotabby
# doing nothing at all. The view says in a file whether its autocorrect is really on; if it is
# not, this run shows nothing about the race and says so instead of passing. Reported with it:
# how many of the fixes were typed in place of the Space.
autocorrect_cases() {
  local fixed=0 slips=0 line expected probe decided
  host_command "autocorrect on"; sleep 0.3
  if [ "$(cat "$HOST_FILES/autocorrect.txt" 2>/dev/null)" != "1" ]; then
    # Not an interruption: the runner starts the whole suite again on exit 2, and this would
    # come out the same every time. Said as a case that was not run, the rest still runs.
    echo "INFO  host autocorrect skipped: the test view did not switch its autocorrect on"; return
  fi
  clear_doc; host_command "self-type teh "; sleep 1.5
  probe=$(doc)
  echo "INFO  host autocorrect: a word the view typed into itself, [teh ], became [$probe]"
  mark
  while IFS='|' read -r line expected; do
    slips=$((slips + 1))
    clear_doc; type_text "$line"
    wait_doc "$expected" 40; sleep 0.8
    if [ "$(doc)" = "$expected" ]; then fixed=$((fixed + 1)); else echo "INFO  host autocorrect: [$line] became [$(doc)]"; fi
  done <<'SLIPS'
they are definately on time |They are definitely on time 
we will seperate them now |We will separate them now 
it is diffrent from that |It is different from that 
I will chekc it now |I will check it now 
SLIPS
  decided=$(since_mark | grep -c "ms: fix typed")
  echo "TIME  host autocorrect: fixes typed in place of the Space: $(since_mark | grep -c "decided (in place of the space)") of $slips"
  check "host autocorrect: every slip is fixed, once, and the words after it stand" "$slips" "$fixed"
  check "host autocorrect: Cotabby typed a fix for every slip, not only the view" "yes" \
    "$([ "$decided" -ge "$slips" ] && echo yes || echo "no, $decided of $slips")"
  host_command "autocorrect off"; sleep 0.3
}

# Tab on the strip in an app that now and then does not answer a read at all. Cotabby gives a
# read 50 ms; a chat app that is busy for a moment misses that, and the read comes back empty,
# exactly like the read of a field that is gone. Taken as that, the strip came down while the
# writer looked at it and Tab went to the app (reported in a chat app: Tab moved the focus to the
# next button). The strip must stay through such a read and Tab must pick the word.
stall_cases() {
  local rounds="${E2E_ROUNDS:-12}" round picked=0 leaked=0 dropped=0 garbled=0 text
  host_command "stall ${E2E_STALL_MS:-90} ${E2E_STALL_EVERY_MS:-400}"; sleep 0.3
  mark
  for round in $(seq 1 "$rounds"); do
    # The strip is left standing for a second, long enough for two reads to go unanswered.
    clear_doc; type_text "Can you send me the "; sleep 0.8
    send "$(printf 'type\t%s' "rep")"
    sleep 1.0
    press 48; sleep 1.6
    text=$(doc)
    case "$(tab_result "$text")" in
      leaked) leaked=$((leaked + 1)) ;;
      dropped) dropped=$((dropped + 1)) ;;
      picked) picked=$((picked + 1)) ;;
      *) garbled=$((garbled + 1)); echo "INFO  Tab left: [$text]" ;;
    esac
  done
  echo "TIME  stalling app: Tab picked the word $picked of $rounds, reached the app $leaked, did nothing $dropped"
  echo "TIME  stalling app: reads left unanswered that kept the field: $(since_mark | grep -c "Field kept: "), strips taken down for a lost field: $(since_mark | grep -c "Word strip hidden: focus moved")"
  check "stalling app: no Tab reached the app" "0" "$leaked"
  check "stalling app: Tab picked the word every time" "$rounds" "$picked"
  check "stalling app: Tab never left anything but the word" "0" "$garbled"
  host_command "stall 0 0"; sleep 0.3
}

# Where the strip used to fall behind or go missing while typing. Most of it only shows in an app
# that is slow to tell Accessibility about a key (Electron, Chromium: 30 to 400 ms), which the
# native test view is not, so the host is told to answer that late (`late 300`). The strip is drawn
# from the keys, so the wait must not show in it.
steady_cases() {
  local words first delays
  host_command "late 300"; sleep 0.3
  clear_doc; mark; type_text "It was a follow-"; sleep 1.5
  quick "slow app: the strip is redrawn at the hyphen, not when the app reports it" "$(strip_delay)" 60
  words=$(strip_now)
  # The strip of the word before is five completions of it. One suggestion that happens to
  # start the same way is not that strip.
  if [ -n "$words" ] && [ "$(printf '%s' "$words" | tr '·' '\n' | grep -ci '^ *follow')" -lt 3 ]; then
    echo "PASS  slow app: after a hyphen the strip is not the one of the word before"; pass=$((pass+1))
  else echo "FAIL  slow app: after a hyphen the strip still completes the word before: [$words]"; fail=$((fail+1)); fi
  if [ -n "$words" ]; then echo "PASS  slow app: after a hyphen the next word is offered"; pass=$((pass+1))
  else echo "FAIL  slow app: no strip after a hyphen"; fail=$((fail+1)); fi
  # 0.4.6: the second half of a compound, and then a pause longer than a spelling bar is held
  # back. The whole token (`user-fac`) used to be flagged as a misspelling, and the bar that came
  # at the pause took the strip down just as the writer looked at it.
  clear_doc; type_text "This page is user-"; sleep 0.6; mark; send "$(printf 'type\t%s' "fac")"; sleep 1.5
  words=$(strip_now)
  if printf '%s' "$words" | tr '·' '\n' | grep -qi '^ *fac'; then
    echo "PASS  compound: the strip completes the half after the hyphen and stays through a pause"; pass=$((pass+1))
  else echo "FAIL  compound: no strip for the half after the hyphen once the writer pauses: [${words:-no strip}]"; fail=$((fail+1)); fi
  check "compound: no spelling bar for the unfinished half" "0" "$(since_mark | grep -c "Offered [0-9]* spelling fix")"
  clear_doc; mark; type_text "They can read/"; sleep 1.5
  quick "slow app: the strip is redrawn at the slash" "$(strip_delay)" 60
  words=$(strip_now)
  if [ -n "$words" ] && [ "$(printf '%s' "$words" | tr '·' '\n' | grep -ci '^ *read')" -lt 3 ]; then
    echo "PASS  slow app: after a slash the strip is not the one of the word before"; pass=$((pass+1))
  else echo "FAIL  slow app: after a slash the strip still completes the word before: [$words]"; fail=$((fail+1)); fi
  # A whole word in one burst: every letter gets its strip from its key. The median is reported
  # and checked; the first letter of a word may wait up to 50 ms for the language model's order.
  clear_doc; type_text "Please send the "; sleep 1.0; mark; send "$(printf 'type\t%s' "documentation")"; sleep 1.5
  delays=$(since_mark | grep -F "Word strip shown " | sed -E 's/.*Word strip shown ([0-9.]+) ms.*/\1/' | sort -n)
  quick "slow app: the strip keeps up with a word typed in one go (median)" \
    "$(printf '%s\n' "$delays" | awk '{ v[NR] = $1 } END { if (NR) print v[int((NR + 1) / 2)] }')" 60
  # Thirteen letters. A strip that waits for the app is drawn for two or three of them.
  if [ "$(printf '%s\n' "$delays" | grep -c .)" -ge 9 ]; then echo "PASS  slow app: a strip is drawn for most letters of that word"; pass=$((pass+1))
  else echo "FAIL  slow app: strips drawn for a 13-letter word: $(printf '%s\n' "$delays" | grep -c .)"; fail=$((fail+1)); fi
  # Tab pressed at once, before the app has reported the last letter: the pick waits for it.
  clear_doc; type_text "Can you send me the "; sleep 1.0; send "$(printf 'type\t%s' "rep")"; press 48; sleep 1.5
  check "slow app: Tab pressed before the app reports the last letter still completes the word" "Can you send me the report " "$(doc)"
  clear_doc; type_text "Can you send me the rep"; sleep 1.5
  press 48; sleep 1.5
  check "slow app: Tab completes a partial word" "Can you send me the report " "$(doc)"
  host_command "late 0"; sleep 0.3

  # Left alone: five seconds after the last key the strip goes, and the next key brings it back.
  clear_doc; type_text "I would like "; sleep 0.8; mark; sleep 5.2
  check "idle: the strip goes away five seconds after the last key" "1" \
    "$(since_mark | grep -c "Word strip hidden: left alone too long")"
  mark; send "$(printf 'type\t%s' "t")"; sleep 1.0
  if [ -n "$(strip_now)" ]; then echo "PASS  idle: the next key brings the strip back"; pass=$((pass+1))
  else echo "FAIL  idle: no strip after typing again"; fail=$((fail+1)); fi
  # The same for whichever list answers a slip the writer stops in: the bar, or the strip when
  # it has the near miss (the bar is then held back). Either one is gone after five seconds.
  clear_doc; mark; type_text "we need a recipt"; sleep 0.8
  if since_mark | grep -q "Offered [0-9]* spelling fix"; then gone="Spelling bar closed: left alone too long"
  else gone="Word strip hidden: left alone too long"; fi
  mark; sleep 5.2
  check "idle: the fix offered for a slip goes five seconds after the last key" "1" "$(since_mark | grep -c "$gone")"
  # And it is offered again at the next key.
  mark; send "$(printf 'type\t%s' "s")"; sleep 1.2
  if since_mark | grep -q "Offered [0-9]* spelling fix" || [ -n "$(strip_now)" ]; then
    echo "PASS  idle: the next key brings an offer back"; pass=$((pass+1))
  else echo "FAIL  idle: nothing offered after typing again"; fail=$((fail+1)); fi

  # A slip in the middle of a word typed in one go: the fix is offered once the writer stops,
  # once, for the letters they stopped at, and not once for every key after the slip.
  clear_doc; mark; send "$(printf 'type\t%s' "we need a recipt")"; sleep 1.5
  check "slip mid-word: the fix is offered once, at the pause" "1" "$(offers_of receipt)"
  pick_offered receipt 3; sleep 1.2
  check "slip mid-word: the offer that came at the pause still takes a pick" "We need a receipt " "$(doc)"

  # A line with no closing mark gets its second look when the writer stops in it. The doubled word
  # is one the sentence rules fix and the word-by-word check cannot see.
  clear_doc; type_text "we should talk about the the plan for next "; sleep 2.5
  check "pause: an unfinished line is proofread when the writer stops" "We should talk about the plan for next " "$(doc)"
  # And not in the middle of typing: the same line typed on without a pause stays as typed until one.
  clear_doc; type_text "we should talk about the the plan for next week and then decide"; sleep 0.2
  check "pause: nothing is rewritten while the writer is still typing" "We should talk about the the plan for next week and then decide" "$(doc)"

  # A word the writer keeps writing: flagged in the first three lines it stands in, then theirs.
  clear_doc
  for line in "please check the zorvex export today" "the zorvex job ran late again" "ask them about zorvex first"; do
    type_text "$line"; sleep 0.6; press 36; sleep 1.2
  done
  mark; type_text "send the zorvex "; sleep 1.5
  check "kept: a word left standing in three lines is no longer flagged" "0" \
    "$(since_mark | grep -c "Offered [0-9]* spelling fix")"

  # A message box grows a line as it fills: the same field with another frame. The strip stays.
  clear_doc; mark; type_text "I would like "; sleep 1.2
  first=$(strip_shown 1)
  mark; host_command nudge-frame; sleep 1.2
  check "frame: a field that changes its frame keeps its strip" "0" "$(since_mark | grep -c "Word strip hidden: ")"
  press 48; sleep 1.0
  check "frame: Tab still types the first word" "I would like $first " "$(doc)"
}

# Self-learning: undoing an auto-fix (deleting it and retyping the word) sticks, and the same word is
# left alone afterwards. The writer's kept-word list is restored when the run ends.
learn_cases() {
  clear_doc; type_text "I saw teh "; sleep 1.5
  check "learn: teh is auto-fixed" "I saw the " "$(doc)"
  for _ in 1 2 3 4; do press 51; sleep 0.1; done
  type_text "teh "; sleep 1.5
  check "learn: retyping the original keeps it" "I saw teh " "$(doc)"
  clear_doc; type_text "we like teh "; sleep 1.5
  check "learn: the kept word is not fixed again" "We like teh " "$(doc)"
  # The same undo with a torn read of the field in the middle of it: a Backspace that lands between
  # Cotabby's read of the selection and its read of the text makes the caret seem to lie past the
  # end. Taken at its word that ended the focus session and the watch on the fix with it, so the
  # undo taught nothing and the word was fixed again. The host serves one such read on request
  # (`tear-read`); the app must read the field again, and the undo must count as before.
  clear_doc; mark; type_text "it broke becuase "; sleep 1.5
  check "learn: becuase is auto-fixed" "It broke because " "$(doc)"
  host_command tear-read; sleep 0.5
  for _ in 1 2 3 4 5 6 7 8; do press 51; sleep 0.1; done
  type_text "becuase "; sleep 1.5
  check "learn: an undo is kept across a torn read of the field" "It broke becuase " "$(doc)"
  # At least the one the host was asked for. The real race can add its own (one did, in the run
  # that changed this check from "exactly one"), and it is read again the same way.
  if [ "$(since_mark | grep -c "Torn read")" -ge 1 ]; then echo "PASS  learn: the torn read was read again"; pass=$((pass+1))
  else echo "FAIL  learn: no torn read was read again"; fail=$((fail+1)); fi
  check "learn: the torn read ended no focus session" "0" "$(since_mark | grep -c "detail=Selection range exceeds")"
  clear_doc; type_text "the monkee "; sleep 1.5
  press 53; sleep 0.3
  for _ in 1 2 3 4 5 6 7; do press 51; sleep 0.08; done
  type_text "monkey "; sleep 1.5
  check "learn: retyping a word yourself keeps your fix" "The monkey " "$(doc)"
  if grep -q '"typed":"monkee"' "$JOURNAL" 2>/dev/null && grep -q selfCorrected "$JOURNAL"; then
    echo "PASS  learn: the self-correction is in the journal"; pass=$((pass+1))
  else
    echo "FAIL  learn: no selfCorrected monkee entry in the journal"; fail=$((fail+1))
  fi
}

# Speed, from the app's own clock: the key that finished the word → the fix handed to the host
# (or the bar shown). Includes the wait for the host to publish the keystroke.
latency() { # label, step name in the app's typing timeline
  grep -E "typing \+[0-9]+ ms: $2" "$LOG" | sed -E 's/.*typing \+([0-9]+) ms.*/\1/' | sort -n | awk -v label="$1" '
    { v[NR] = $1 } END { if (NR) printf "TIME  %s: median %d ms, 90%% within %d ms, slowest %d ms (%d samples)\n",
      label, v[int((NR + 1) / 2)], v[int(NR * 0.9 + 0.5)], v[NR], NR }'
}
report_latency() {
  latency "key to automatic fix" "fix typed"
  latency "key to spelling bar" "bar shown"
}

if [ "${E2E_ONLY:-}" = speed ]; then
  send "$(printf 'pace\t%s' "${E2E_PACE:-45}")"
  # E2E_SAMPLE=<file>: also record where Cotabby Dev's threads spend the run (1 ms stack samples).
  if [ -n "${E2E_SAMPLE:-}" ]; then sample "Cotabby Dev" 40 1 -file "$E2E_SAMPLE" > /dev/null 2>&1 & fi
  for line in "it broke becuase " "I think teh " "we went to teh store and it was definately closed " \
      "my freind said she recieved it yesterday " "tomorow we will go untill it is dark " \
      "I beleive that thier house is diffrent " "we realy want to acheive somthing " \
      "she was suprised by the wierd noise " "it is neccessary to seperate them " "wich one do you want "; do
    clear_doc; type_text "$line"; sleep 0.8
    echo "TYPED $line→ $(doc)"
  done
  report_latency
  # Where the time went for each automatic fix: the app's own timeline since the finishing key.
  grep -E "typing \+[0-9]+ ms" "$LOG" | sed -E 's/^.*typing \+//' \
    | awk '/host published/ { line = "" } { line = line " | " $0 } /fix typed/ { print "STEPS" line; line = "" }'
  echo "$pass passed, $fail failed  (log: $LOG)"; exit 0
fi

# E2E_ONLY=shot E2E_SHOT=<file.png>: type a line, move the strip's highlight with Right, and save
# a picture of the screen for a visual check (needs Screen Recording for whatever runs this).
if [ "${E2E_ONLY:-}" = shot ]; then
  clear_doc
  # E2E_HOST_LOOK=light|dark sets the test window's appearance for the picture.
  if [ -n "${E2E_HOST_LOOK:-}" ]; then host_command "$E2E_HOST_LOOK"; sleep 0.5; fi
  # E2E_SHOT_TEXT=<text> shows whatever that text brings up (a misspelling for the spelling bar)
  # instead of the word strip. E2E_HOLD=<seconds> keeps it on screen first, for a picture taken by
  # another tool when this shell is not allowed to capture the screen.
  if [ -n "${E2E_SHOT_TEXT:-}" ]; then
    type_text "$E2E_SHOT_TEXT"; sleep 1.2
  else
    type_text "I would like "; sleep 1.2
    press 124; sleep 0.6
  fi
  # E2E_SHOT_KEY="<key code><TAB><modifiers>" presses one more key just before the picture, e.g.
  # $'8\tctrl,option' for the on/off notice (press it twice in a row with E2E_SHOT_KEY_TWICE=1).
  if [ -n "${E2E_SHOT_KEY:-}" ]; then
    send "$(printf 'key\t%s' "$E2E_SHOT_KEY")"; sleep 0.4
    if [ -n "${E2E_SHOT_KEY_TWICE:-}" ]; then sleep 2.2; send "$(printf 'key\t%s' "$E2E_SHOT_KEY")"; sleep 0.4; fi
  fi
  sleep "${E2E_HOLD:-0}"
  # The app takes the picture (it holds the Screen Recording grant); the shell's own attempt is the
  # fallback for a build without that command.
  send "shot	${E2E_SHOT:-/tmp/cotabby-strip.png}"; sleep 0.5
  [ -s "${E2E_SHOT:-/tmp/cotabby-strip.png}" ] || screencapture -x "${E2E_SHOT:-/tmp/cotabby-strip.png}"
  echo "SHOT  ${E2E_SHOT:-/tmp/cotabby-strip.png}"; exit 0
fi

# The sentence model (only when its file is installed): a finished sentence is reread by the model
# and the words it is sure of are retyped in place. The word-level check only offers a bar for these
# (a capitalized unknown word is never fixed unasked), so what lands in the document is the model's.
SENTENCE_MODEL="$HOME/Library/Application Support/Cotabby Dev/SentenceModel/spelling-qwen3-0.6b-q8_0.gguf"
model_cases() {
  if [ ! -f "$SENTENCE_MODEL" ] && [ ! -f "/Applications/Cotabby Dev.app/Contents/Resources/$(basename "$SENTENCE_MODEL")" ]; then
    echo "INFO  sentence model not installed; its cases are skipped"; return
  fi
  mark model
  case_type "sentence model: misspelled names" "I drive a Tyoda Corola to work. " "I drive a Toyota Corolla to work. "
  # A fix the model is less sure of is offered on the review card instead; Tab takes it.
  clear_doc; type_text "We deployed the Kubernetis cluster on Tuesday. "; sleep 1.5
  if [ "$(doc)" != "We deployed the Kubernetes cluster on Tuesday. " ]; then press 48; sleep 1.2; fi
  check "sentence model: technical term, applied or offered" "We deployed the Kubernetes cluster on Tuesday. " "$(doc)"
  case_type "sentence model: place name" "She studied at the Massachusets Institute of Technology. " "She studied at the Massachusetts Institute of Technology. "
  case_type "sentence model: correct names untouched" "Nguyen and Okafor reviewed the Kubernetes manifests. " "Nguyen and Okafor reviewed the Kubernetes manifests. "
  case_type "sentence model: correct sentence untouched" "The meeting starts at noon on Friday. " "The meeting starts at noon on Friday. "
  # How long the model took for each sentence it fixed, from the app's own log.
  grep -oE "Sentence model: fixes to type.*\(([0-9]+) ms\)" "$LOG" | grep -oE "[0-9]+ ms" | tr '\n' ' ' | sed 's/^/TIME  sentence model, finished sentence to fix decided: /; s/$/\n/'
}

# The on/off shortcut (Control+Option+C unless the writer rebound it, in which case this is skipped):
# off leaves a misspelling alone and takes down a spelling bar that was up, on brings fixes back.
toggle_cases() {
  if [ "$(defaults read "$DOMAIN" cotabbyGlobalToggleKeyChosen 2>/dev/null)" = 1 ] \
    && [ "$(defaults read "$DOMAIN" cotabbyGlobalToggleKeyCode 2>/dev/null):$(defaults read "$DOMAIN" cotabbyGlobalToggleKeyModifiers 2>/dev/null)" != "8:12" ]; then
    echo "INFO  the toggle shortcut was changed from its default; its cases are skipped"; return
  fi
  local toggle; toggle="$(printf 'key\t8\tctrl,option')"
  clear_doc; type_text "I have a questoi"; sleep 1.0
  mark toggle; send "$toggle"; sleep 0.8
  if since_mark | grep -q "Toggle tap consumed"; then
    echo "PASS  toggle: the shortcut reached Cotabby"; pass=$((pass+1))
  else echo "FAIL  toggle: no sign of the shortcut in the log"; fail=$((fail+1)); fi
  check "toggle: the shortcut itself types nothing" "I have a questoi" "$(doc)"
  # Not `teh`: the learning cases above keep it on purpose, and a kept word is left alone by every
  # stage from then on, the sentence model included.
  case_type "toggle: off leaves a misspelling alone" "Did you recieve it. " "Did you recieve it. "
  send "$toggle"; sleep 2.0
  # What was written with Cotabby off stays as written when it comes back on. (It used to be
  # "fixed" at that instant, by an edit whose deletes were lost: `recieve it. eive it. `.)
  check "toggle: switching back on leaves what was typed while off" "Did you recieve it. " "$(doc)"
  case_type "toggle: on fixes it again" "Did you recieve mine. " "Did you receive mine. "
}

# Tense in the word strip: with the letters that several forms of a verb share typed, Tab takes
# the form the sentence calls for. Needs the language model; each case is only required when the
# engine (the CLI, same model) also puts that form first, so a weaker installed model reports
# what it prefers instead of failing.
# A word typed straight in front of another, with no space yet (`I want to g|home now`): until
# 0.4.31 its letters were taken for the front half of a word being edited, so neither the strip
# nor the spelling bar came. The caret is put there with Left, as a writer going back would.
# E2E_ONLY=insert
caret_back() { local n; for n in $(seq 1 "$1"); do press 123; done; sleep 0.6; }
insert_cases() {
  local got first
  clear_doc; type_text "I want to home now"; sleep 1.0; caret_back 8
  mark; send "$(printf 'type\t%s' "g")"; sleep 1.4
  first=$(strip_now | awk -F ' · ' '{ print $1 }')
  if [[ "$first" == g* ]]; then echo "PASS  insert: the strip comes for a new word in front of another ($first)"; pass=$((pass+1));
  else echo "FAIL  insert: no strip for a new word in front of another: got [$(strip_now)]"; fail=$((fail+1)); fi
  press 48; sleep 1.0; got=$(doc)
  if [[ "$got" =~ ^I\ want\ to\ g[a-z\']+\ home\ now$ ]]; then echo "PASS  insert: Tab types the word and a space"; pass=$((pass+1));
  else echo "FAIL  insert: Tab in front of a word: got [$got]"; fail=$((fail+1)); fi
  sleep 0.6; press 48; sleep 1.0; got=$(doc)
  if [[ "$got" =~ ^I\ want\ to\ g[a-z\']+\ [a-z\']+\ home\ now$ ]]; then echo "PASS  insert: a second Tab types the next word too"; pass=$((pass+1));
  else echo "FAIL  insert: second Tab in front of a word: got [$got]"; fail=$((fail+1)); fi

  clear_doc; type_text "I have a here"; sleep 1.0; caret_back 4
  mark; send "$(printf 'type\t%s' "questoi")"; sleep 1.4
  press 48; sleep 1.2
  check "insert: a slip in front of a word is fixed with Tab and kept apart" "I have a question here" "$(doc)"

  clear_doc; type_text "I want to gold"; sleep 1.0; caret_back 2
  mark; send "$(printf 'type\t%s' "o")"; sleep 1.4
  check "insert: a letter typed inside a word still gets no strip" "" "$(strip_now)"

  # A slip typed into the middle of a messy line (brackets, a link, numbers), finished with a
  # Space: it is fixed like one at the end, and nothing else in the line changes. Not `teh` or
  # `becuase`: learn_cases undoes their fixes, and the app then rightly leaves both alone.
  clear_doc; type_text "It broke (see https://example.com/a?b=2) on [day 3]."; sleep 1.0; caret_back 43
  send "$(printf 'type\t%s' "yesterdya ")"; sleep 1.4
  check "messy line: a slip typed in the middle is fixed and nothing else moves" \
    "It broke yesterday (see https://example.com/a?b=2) on [day 3]." "$(doc)"
  clear_doc; type_text "We met {v2} and (maybe) more."; sleep 1.0; caret_back 13
  send "$(printf 'type\t%s' "thier ")"; sleep 1.4
  check "messy line: a slip typed before brackets is fixed" "We met {v2} and their (maybe) more." "$(doc)"

  clear_doc; type_text "I want to "; sleep 1.4
  press 124; sleep 0.4
  mark; send "$(printf 'type\t%s' "g")"; sleep 1.4
  first=$(strip_now | awk -F ' · ' '{ print $1 }')
  if [[ "$first" == g* ]]; then echo "PASS  arrow: a letter after the highlight moved draws a new strip ($first)"; pass=$((pass+1));
  else echo "FAIL  arrow: the strip after Right and a letter: got [$(strip_now)]"; fail=$((fail+1)); fi
}

tense_case() { # typed text, the form expected first, the document after Tab
  local preferred; preferred=$(strip_word "$1" 1)
  if [ "$preferred" != "$2" ]; then echo "INFO  tense not checked: after [$1] this model prefers [$preferred], not [$2]"; return; fi
  clear_doc; type_text "$1"; sleep 1.4
  press 48; sleep 1.0
  check "tense: [$1] + Tab types [$2]" "$3" "$(doc)"
}
tense_cases() {
  if [ -z "$STRIP_LM" ] || [ -z "$(strip_word "I would like " 1)" ]; then
    echo "INFO  tense checks skipped: no language model or no cotabby-spell CLI"; return
  fi
  tense_case "Yesterday we walk" "walked" "Yesterday we walked "
  tense_case "She is still walk" "walking" "She is still walking "
  tense_case "He has already finish" "finished" "He has already finished "
  tense_case "Every morning she walk" "walks" "Every morning she walks "
  tense_case "Last week I bou" "bought" "Last week I bought "
  tense_case "They were eat" "eating" "They were eating "
  # How long the model took, from the app's own log.
  grep -oE "Word language model: (answer|refinement|look-ahead|ready ahead) in [0-9.]+ ms" "$LOG" | sed 's/ready ahead/ready-ahead/' | awk '{ print $4, $6 }' | sort -k1,1 -k2,2n \
    | awk '{ n[$1]++; v[$1, n[$1]] = $2 } END { for (k in n) printf "TIME  word language model, %s: median %.1f ms over %d\n", k, v[k, int((n[k] + 1) / 2)], n[k] }'
}

# Typing straight on into the next sentence, without the per-word pauses: the model's fix either
# lands whole or is dropped, and what the writer typed after the sentence is never damaged.
# E2E_ONLY=flow E2E_PACE=<ms per key>
flow_case() { # name, text typed in one go, text when the fix landed, text when it was dropped
  clear_doc
  send "$(printf 'pace\t%s' "${E2E_PACE:-120}")"; send "$(printf 'type\t%s' "$2")"; send "$(printf 'pace\t45')"
  sleep 2
  local got; got="$(doc)"
  if [ "$got" = "$3" ]; then echo "PASS  $1 (fix landed)"; pass=$((pass+1))
  elif [ "$got" = "$4" ]; then echo "PASS  $1 (fix dropped, text intact)"; pass=$((pass+1))
  else echo "FAIL  $1: got [$got]"; fail=$((fail+1)); fi
}
flow_cases() {
  if [ ! -f "$SENTENCE_MODEL" ]; then echo "INFO  sentence model not installed; its cases are skipped"; return; fi
  # A different sentence every round: typing the same misspelled sentence again looks like the
  # writer undoing the fix, after which it is left alone on purpose.
  local typed=("I drive a Tyoda Corola to work. It is fast and cheap to run. "
               "She studied at the Massachusets Institute. Then she moved to Boston. "
               "My sister bought a Tyoda last week. She likes it a lot. "
               "We flew to Massachusets in the spring. The weather was mild. "
               "He sold the old Corola to a friend. Nobody was surprised. "
               "They opened an office in Massachusets today. Everyone was there. ")
  local fixed=("I drive a Toyota Corolla to work. It is fast and cheap to run. "
               "She studied at the Massachusetts Institute. Then she moved to Boston. "
               "My sister bought a Toyota last week. She likes it a lot. "
               "We flew to Massachusetts in the spring. The weather was mild. "
               "He sold the old Corolla to a friend. Nobody was surprised. "
               "They opened an office in Massachusetts today. Everyone was there. ")
  local index
  for index in "${!typed[@]}"; do
    flow_case "typing on past sentence $((index + 1)), ${E2E_PACE:-120} ms a key" "${typed[$index]}" "${fixed[$index]}" "${typed[$index]}"
  done
}

if [ "${E2E_ONLY:-}" = flow ]; then
  flow_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

# E2E_ONLY=settings E2E_SETTING=<SettingsItem id> E2E_SHOT=<file.png>
if [ "${E2E_ONLY:-}" = settings ]; then
  send "$(printf 'settings\t%s\t%s\t%s' "${E2E_SETTING:-trainingData}" "${E2E_SHOT:-/tmp/cotabby-settings.png}" "${E2E_SETTINGS_HEIGHT:-}")"
  sleep 1; echo "SHOT  ${E2E_SHOT:-/tmp/cotabby-settings.png}  (log: $LOG)"; exit 0
fi

# The training record, switched on for this run: a finished sentence and the fix made in it are
# written to the file, and nothing is written about a sentence typed while Cotabby is off.
training_cases() {
  clear_doc; type_text "I saw teh cat today. "; sleep 2.5
  if grep -q '"event":"sentence".*"text":"I saw the cat today."' "$TRAINING" 2>/dev/null; then
    echo "PASS  training: the finished sentence is saved"; pass=$((pass+1))
  else echo "FAIL  training: sentence not in the file: $(cat "$TRAINING" 2>/dev/null)"; fail=$((fail+1)); fi
  clear_doc; type_text "It was a nice day. "; sleep 2.0
  if grep -q '"final":"the".*"typed":"teh"' "$TRAINING" 2>/dev/null; then
    echo "PASS  training: the kept fix is saved with what was typed"; pass=$((pass+1))
  else echo "FAIL  training: fix not in the file: $(cat "$TRAINING" 2>/dev/null)"; fail=$((fail+1)); fi
  # A sentence the sentence model fixes: the fix is saved with both whole sentences, and the
  # sentence that is saved is the corrected one, character for character (the export joins on it).
  clear_doc; type_text "I drive a Tyoda Corola to work. "; sleep 2.0; type_text "It runs well. "; sleep 2.0
  if grep -q '"corrected":"I drive a Toyota Corolla to work.".*"kept":true.*"original":"I drive a Tyoda Corola to work."' "$TRAINING" 2>/dev/null \
    && grep -q '"event":"sentence".*"text":"I drive a Toyota Corolla to work."' "$TRAINING"; then
    echo "PASS  training: a kept sentence fix is saved with the sentence before and after"; pass=$((pass+1))
  else echo "FAIL  training: sentence fix not in the file: $(cat "$TRAINING" 2>/dev/null)"; fail=$((fail+1)); fi
  # The record of how it got there: which build wrote it, what the engine decided about the word
  # before the writer reacted, what the strip showed for the words, what the sentence model made of
  # each word it changed, and where each line stood in the launch.
  if head -1 "$TRAINING" | grep -q '"event":"session".*"version":"'; then
    echo "PASS  training: the first line says which build and models wrote the rest"; pass=$((pass+1))
  else echo "FAIL  training: no session line first: $(head -1 "$TRAINING" 2>/dev/null)"; fail=$((fail+1)); fi
  if grep -q '"action":"fixed".*"candidates":\[{[^]]*"term":"the".*"event":"decision".*"typed":"teh"' "$TRAINING" 2>/dev/null; then
    echo "PASS  training: the engine's decision is saved with its candidates"; pass=$((pass+1))
  else echo "FAIL  training: no decision line for teh: $(grep decision "$TRAINING" 2>/dev/null)"; fail=$((fail+1)); fi
  if grep -q '"event":"strip".*"last":\["' "$TRAINING" 2>/dev/null; then
    echo "PASS  training: what the strip showed for a word is saved"; pass=$((pass+1))
  else echo "FAIL  training: no strip line: $(cat "$TRAINING" 2>/dev/null)"; fail=$((fail+1)); fi
  if grep -q '"event":"sentencePass".*"text":"I drive a Tyoda Corola to work.".*"action":"fixed".*"typed":"Tyoda".*"written":"Toyota"' "$TRAINING" 2>/dev/null; then
    echo "PASS  training: the sentence model's confidence in each changed word is saved"; pass=$((pass+1))
  else echo "FAIL  training: no sentence pass line: $(grep sentencePass "$TRAINING" 2>/dev/null)"; fail=$((fail+1)); fi
  if [ "$(grep -c '"ms":[0-9]*,"n":[0-9]*' "$TRAINING")" = "$(wc -l < "$TRAINING" | tr -d ' ')" ]; then
    echo "PASS  training: every line has its place and time within the launch"; pass=$((pass+1))
  else echo "FAIL  training: a line without a stamp: $(grep -v '"ms":' "$TRAINING" 2>/dev/null)"; fail=$((fail+1)); fi
  if grep -Eq '"(time|date|timestamp)":' "$TRAINING" 2>/dev/null; then
    echo "FAIL  training: a clock time was saved"; fail=$((fail+1))
  else echo "PASS  training: no clock time is saved"; pass=$((pass+1)); fi
  send "$(printf 'key\t8\tctrl,option')"; sleep 0.8
  clear_doc; type_text "This one stays private. "; sleep 2.5
  send "$(printf 'key\t8\tctrl,option')"; sleep 0.8
  if grep -q "stays private" "$TRAINING" 2>/dev/null; then
    echo "FAIL  training: a sentence typed while Cotabby was off was saved"; fail=$((fail+1))
  else echo "PASS  training: nothing is saved while Cotabby is off"; pass=$((pass+1)); fi
  echo "INFO  training log: $(wc -l < "$TRAINING" | tr -d ' ') lines"
}

if [ "${E2E_ONLY:-}" = training ]; then
  training_cases
  cp "$TRAINING" "${E2E_TRAINING_COPY:-/dev/null}" 2>/dev/null
  if [ -n "${E2E_SHOT:-}" ]; then
    send "$(printf 'settings\ttrainingData\t%s\t%s' "$E2E_SHOT" "${E2E_SETTINGS_HEIGHT:-}")"; echo "SHOT  $E2E_SHOT"
  fi
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

# E2E_ONLY=fieldprobe: the one-line-field Tab case several times with Cotabby Dev off, then on. A
# word that appears while it is off was typed by something else (another typing assistant, or
# macOS), which is how a failing strip check is told apart from a real one.
if [ "${E2E_ONLY:-}" = fieldprobe ]; then
  for state in off on; do
    clear_doc
    if [ "$state" = off ]; then send "$(printf 'key\t8\tctrl,option')"; sleep 0.8; fi
    for round in 1 2 3 4 5; do
      host_command focus-field; sleep 0.4
      type_text "I would like "; sleep 1.2
      press 48; sleep 1.0
      echo "PROBE  Cotabby $state, round $round: [$(cat "$HOST_FILES/field.txt")]"
      host_command clear-field; sleep 0.3
    done
    if [ "$state" = off ]; then focus_doc; host_command focus-text; send "$(printf 'key\t8\tctrl,option')"; sleep 0.8; fi
  done
  exit 0
fi

if [ "${E2E_ONLY:-}" = tense ]; then
  tense_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = toggle ]; then
  toggle_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = model ]; then
  model_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

# E2E_ONLY=tornread: a Backspace can land between the app's read of the field's selection and its
# read of the text, and the selection then seems to lie past the end. The app reads such a field
# once more (`FocusSnapshotResolver.resolveSnapshot`); believed as it stood, it ended the focus
# session and with it the watch on a fix just made. This deletes a few hundred characters key by
# key and reports how often a read came back torn and whether any was still torn the second time.
if [ "${E2E_ONLY:-}" = tornread ]; then
  for _ in $(seq 1 "${E2E_ROUNDS:-4}"); do
    clear_doc; type_text "one two three four five six seven eight nine ten eleven twelve thirteen "
    for _ in $(seq 1 70); do press 51; done
  done
  sleep 0.5
  torn=$(grep -c "Torn read" "$LOG"); believed=$(grep -c "detail=Selection range exceeds" "$LOG")
  echo "INFO  reads that came back torn and were read again: $torn"
  check "torn read: none is taken for a field that went away" "0" "$believed"
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = insert ]; then
  insert_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = learn ]; then
  learn_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = predict ]; then
  predict_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = busy ]; then
  busy_cases
  stall_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = autocorrect ]; then
  autocorrect_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = barkeys ]; then
  bar_key_cases
  echo; echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = pause ]; then
  passed_offer_cases
  problem_note_cases
  echo; echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = steady ]; then
  steady_cases
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

if [ "${E2E_ONLY:-}" = review ]; then
  for attempt in 1 2 3 4 5; do
    clear_doc; type_text "Honestly I went their yesterday. "; sleep 1.5
    press 48; sleep 1.2
    check "review card attempt $attempt" "Honestly I went there yesterday. " "$(doc)"
  done
  echo "$pass passed, $fail failed  (log: $LOG)"; [ $fail -eq 0 ]; exit
fi

case_type "auto-fix transposition" "I think teh " "I think the "
case_type "auto-fix mid-sentence" "it broke becuase " "It broke because "
# The second judge is off unless turned on (0.4.7): a finger slip the first model only offers
# is left a question, and so is a form with two close readings.
case_type "auto-fix: a slip the first model only offers stays a question" "please revirw " "Please revirw "
case_type "auto-fix: two close readings stay a question" "we sayed " "We sayed "
case_type "apostrophe repair" "I dont " "I don't "
case_type "correct text untouched" "over there " "Over there "
case_type "case preserved" "Teh " "The "

case_type "capitalize sentence starts" "hello there. how are you " "Hello there. How are you "
case_type "capitalize pronoun" "so i think " "So I think "
case_type "sentence pass: doubled word" "We went to the the store today. " "We went to the store today. "
case_type "sentence pass: comma spacing" "Hello ,world is here. " "Hello, world is here. "

clear_doc; mark review; type_text "Honestly I went their yesterday. "; sleep 1.5
press 48; sleep 1.2
check "review card: Tab applies the wrong-word fix" "Honestly I went there yesterday. " "$(doc)"

# At the caret only the words before it are known, so the case is one where they already settle it
# (`went their` could still become `went their way`; the sentence pass above covers that one).
clear_doc; mark realword; type_text "I want to go their "; sleep 1.2
if since_mark realword | grep -q "Offered [0-9]* spelling fix"; then echo "PASS  real-word bar shown"; pass=$((pass+1)); else echo "FAIL  real-word bar not shown"; fail=$((fail+1)); fi
press 48; sleep 1
check "real-word bar Tab applies" "I want to go there " "$(doc)"

# Slot 1 of the bar is the word as typed; Up moves to it and Tab keeps it. Only when it is the
# bar that answers this slip: with the near miss on the strip there is no slot for the word as
# typed, and Up there is the app's key. The bar's own keys are covered by its unit tests.
clear_doc; mark keep; type_text "ask Kubernets"; sleep 1.2
if since_mark keep | grep -q "Offered [0-9]* spelling fix"; then
  press 126; sleep 0.2; press 48; sleep 1
  check "keep typed word via bar" "Ask Kubernets " "$(doc)"
else echo "INFO  keep typed word via bar not checked: the strip answered this slip"; fi

# A slip the writer stops in. In the bar slot 1 is the word as typed, slot 2 the first fix
# (recipe), slot 3 the second (receipt); the strip has no slot for the word as typed.
clear_doc; mark; type_text "we need a recipt"; sleep 1.2
# On the strip, whichever word stands third: the order follows what the writer has typed lately, and
# `receipt` was not among the five every day.
if since_mark | grep -q "Offered [0-9]* spelling fix"; then third=receipt; else third=$(strip_now | awk -F ' · ' '{ print $3 }'); fi
press_option 20; sleep 1.2
check "offer: Option and a digit pick the word in that slot" "We need a $third " "$(doc)"
bar_key_cases
passed_offer_cases
problem_note_cases

clear_doc; type_text "I will meat "; sleep 1.2
press 48; sleep 1.2
check "homophone bar: meat to meet with Tab" "I will meet " "$(doc)"

# Words joined by a dot or a slash (a table name, `read/write`): the word after the mark is helped
# like any other, but nothing there is changed without asking.
clear_doc; type_text "The table name is users.nmae"; sleep 1.2
press 48; sleep 1.2
check "joined words: Tab takes the offered fix after a dot" "The table name is users.name " "$(doc)"
case_type "joined words: a slip after a dot is not changed unasked" "The table name is users.nmae and " "The table name is users.nmae and "
if [ -n "$(strip_word "It is read/wri" 1)" ]; then
  joined_first=$(strip_word "It is read/wri" 1)
  clear_doc; type_text "It is read/wri"; sleep 1.2
  press 48; sleep 1.0
  check "joined words: the strip completes a word begun after a slash" "It is read/$joined_first " "$(doc)"
fi

clear_doc; type_text "I have a questoi"; sleep 1.2
press 48; sleep 0.8; type_text "."; sleep 1.0
got=$(doc)
if [[ "$got" == *". " && "$got" != *" ." ]]; then echo "PASS  bar: a period after a mid-word pick sits against the word"; pass=$((pass+1));
else echo "FAIL  bar: period after a mid-word pick: got [$got]"; fail=$((fail+1)); fi

# Ghost text: the model may reasonably decline one prompt, so try a few and require that at least one
# produces a suggestion that Tab inserts.
ghost_result="none"
for prompt in "Thanks for the update, I will " "Can we move the meeting to " "I am writing to let you know that "; do
  clear_doc; type_text "$prompt"; sleep 3
  if tail -n 400 "$LOG" | grep -qiE "replace ghost text|low power"; then ghost_result="paused"; break; fi
  before=$(doc); press 48; sleep 1; after=$(doc)
  if [ ${#after} -gt $((${#before} + 1)) ]; then ghost_result="accepted"; break; fi
done
case "$ghost_result" in
  accepted) echo "PASS  ghost text accepted with Tab"; pass=$((pass+1)) ;;
  paused) echo "INFO  ghost text not checked: paused (word strip on, or Low Power Mode with the on-device model)" ;;
  *) echo "FAIL  no ghost text accepted in three prompts"; fail=$((fail+1)) ;;
esac

learn_cases
predict_cases
insert_cases
steady_cases
# Six rounds in the full run; E2E_ONLY=busy runs twelve.
E2E_ROUNDS="${E2E_ROUNDS:-6}" E2E_SLOW_MS="${E2E_SLOW_MS:-30}" busy_cases
E2E_ROUNDS="${E2E_ROUNDS:-6}" stall_cases
autocorrect_cases
tense_cases
model_cases
toggle_cases
report_latency
echo "$pass passed, $fail failed  (log: $LOG)"
[ $fail -eq 0 ]
