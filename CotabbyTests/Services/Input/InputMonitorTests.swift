import XCTest
@testable import Cotabby

/// Tests for the event-tap boundary around suggestion acceptance.
///
/// The key invariant is ownership: the listen-only observer may classify ordinary typing, but it
/// must not perform acceptance because it cannot consume the original key event. The active default
/// tap owns acceptance so "insert suggestion" and "swallow this key" stay one decision.
final class InputMonitorTests: XCTestCase {
    /// XCTest's app-host memory checker can deallocate `@MainActor` service objects outside the
    /// executor context Swift expects, which currently crashes in the runtime's actor deinit path.
    /// These tests create only a small fixed number of monitors, so retaining them for the test
    /// process lifetime keeps the tests focused on routing behavior instead of deinit mechanics.
    @MainActor private static var retainedMonitors: [InputMonitor] = []

    // MARK: - Holding the writer's keys during a deleting edit

    func test_keyTypedDuringADeletingEdit_isHeldAndNotActedOnYet() throws {
        try runOnMainActor {
            // #given an edit of Cotabby's is still going out
            let monitor = makeMonitor()
            monitor.isHoldingTyping = true
            var observed = 0
            monitor.onEvent = { _ in observed += 1; return true }
            let key = try Self.keyDown(34, timestamp: 1_001)

            // #when the writer's key reaches the observer and then the active tap
            _ = monitor.handleObserverTap(type: .keyDown, event: key)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: key)

            // #then the app has not acted on it and the host does not get it
            XCTAssertEqual(observed, 0)
            XCTAssertNil(delivered)
        }
    }

    func test_replayOfAHeldTab_thatTheConsumingTapIsHandedFirst_isHeardBeforeItIsDecided() throws {
        try runOnMainActor {
            // #given a strip that takes Tab once it has heard it, and a Tab held during an edit
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { false }
            var heard = 0
            monitor.onEvent = { _ in heard += 1; return false }
            monitor.emojiCaptureKeyDecider = { _ in heard > 0 ? .consume : .notHandled }
            monitor.isHoldingTyping = true
            let tab = try Self.keyDown(48, timestamp: 7_001)
            _ = monitor.handleObserverTap(type: .keyDown, event: tab)
            XCTAssertNil(monitor.handleAcceptTap(type: .keyDown, event: tab))
            monitor.isHoldingTyping = false

            // #when its replay, with the same stamp, reaches the consuming tap before the
            // listening tap
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: try Self.replay(of: tab))

            // #then the strip hears it first and the Tab is kept from the app
            XCTAssertEqual(heard, 1)
            XCTAssertNil(delivered)
        }
    }

    func test_replayedKey_isJudgedByTheTapAsItStandsNow_notByWhenItWasPressed() throws {
        try runOnMainActor {
            // #given a panel that takes the key, and a tap that was switched off and on again
            // after the key was pressed (during the hold)
            let (monitor, _) = makeFixingMonitor(ready: false)
            monitor.emojiCaptureKeyDecider = { _ in .consume }
            monitor.isConsumingTapOffOverride = { false }
            monitor.consumingTapOnSince = 5_000_000_000
            var reports = 0
            monitor.onClaimedKeyReachedTheApp = { _ in reports += 1 }
            var couldBeKept: [Bool] = []
            monitor.onEvent = { [unowned monitor] _ in
                couldBeKept.append(monitor.canConsumeKeysNow)
                return false
            }

            // #when the replay of that key is heard and then reaches the consuming tap
            let replay = try Self.replay(of: try Self.keyDown(48, timestamp: 4_990_000_000))
            _ = monitor.handleObserverTap(type: .keyDown, event: replay)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: replay)

            // #then it counts as a key that can be kept: no report, and it is kept
            XCTAssertEqual(reports, 0)
            XCTAssertEqual(couldBeKept, [true])
            XCTAssertNil(delivered)
        }
    }

    func test_holdLastsUntilTheEditsOwnKeysHaveComeThroughTheTap() throws {
        try runOnMainActor {
            // #given a fix of two keys is being typed, and the writer's next key is held behind it
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { false }
            var replayed: [CGEvent] = []
            monitor.replayHeldKeys = { keys, done in replayed += keys; done() }
            monitor.holdTypingWhileEditsDrain(ownKeyDowns: 2)
            let key = try Self.keyDown(34, timestamp: 3_001)
            _ = monitor.handleObserverTap(type: .keyDown, event: key)
            XCTAssertNil(monitor.handleAcceptTap(type: .keyDown, event: key))

            // #when only the first of the fix's keys has come through, long after posting both
            // was expected to be over (the posting queue ran late)
            _ = monitor.handleAcceptTap(type: .keyDown, event: try Self.ownKeyDown(timestamp: 3_002))
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))

            // #then the writer's key is still held: let go now it would land inside the fix
            XCTAssertTrue(monitor.isHoldingTyping)
            XCTAssertTrue(replayed.isEmpty)

            // #when the last key of the fix comes through
            _ = monitor.handleAcceptTap(type: .keyDown, event: try Self.ownKeyDown(timestamp: 3_003))
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))

            // #then the held key is typed after it, and the hold is over once that key has
            // come through the tap in its turn
            XCTAssertEqual(replayed.count, 1)
            XCTAssertTrue(monitor.isHoldingTyping)
            _ = monitor.handleObserverTap(type: .keyDown, event: replayed[0])
            _ = monitor.handleAcceptTap(type: .keyDown, event: replayed[0])
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            XCTAssertFalse(monitor.isHoldingTyping)
        }
    }

    func test_heldKeysAreReplayedOneAtATime_eachAfterTheOneBeforeHasPassedTheTap() throws {
        try runOnMainActor {
            // #given two of the writer's keys held behind an edit of one key
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { false }
            var replayed: [CGEvent] = []
            monitor.replayHeldKeys = { keys, done in replayed += keys; done() }
            monitor.holdTypingWhileEditsDrain(ownKeyDowns: 1)
            for stamp in [UInt64(4_001), 4_002] {
                let key = try Self.keyDown(34, timestamp: stamp)
                _ = monitor.handleObserverTap(type: .keyDown, event: key)
                XCTAssertNil(monitor.handleAcceptTap(type: .keyDown, event: key))
            }

            // #when the edit's key has come through
            _ = monitor.handleAcceptTap(type: .keyDown, event: try Self.ownKeyDown(timestamp: 4_003))
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))

            // #then only the first key has gone out: the second waits for it to pass the tap
            XCTAssertEqual(replayed.map(\.timestamp), [4_001])

            // #when it passes
            _ = monitor.handleObserverTap(type: .keyDown, event: replayed[0])
            _ = monitor.handleAcceptTap(type: .keyDown, event: replayed[0])
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))

            // #then the second follows
            XCTAssertEqual(replayed.map(\.timestamp), [4_001, 4_002])
        }
    }

    func test_replayedKeyThatSetsOffAnEdit_keepsTheNextHeldKeyBehindThatEdit() throws {
        try runOnMainActor {
            // #given a Space and a letter held behind a pick's one key, and a fix ready for the Space
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { false }
            var replayed: [CGEvent] = []
            monitor.replayHeldKeys = { keys, done in replayed += keys; done() }
            monitor.onEvent = { _ in true }
            monitor.fixInPlaceOfKey = FixInPlaceOfKey(mayComeAtNextKey: { false }, isReady: { true }, type: { [unowned monitor] in
                monitor.holdTypingWhileEditsDrain(ownKeyDowns: 4)
                return true
            })
            monitor.holdTypingWhileEditsDrain(ownKeyDowns: 1)
            let space = try Self.keyDown(49, timestamp: 5_001)
            let letter = try Self.keyDown(13, timestamp: 5_002)
            for key in [space, letter] {
                _ = monitor.handleObserverTap(type: .keyDown, event: key)
                XCTAssertNil(monitor.handleAcceptTap(type: .keyDown, event: key))
            }
            _ = monitor.handleAcceptTap(type: .keyDown, event: try Self.ownKeyDown(timestamp: 5_003))
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            XCTAssertEqual(replayed.map(\.timestamp), [5_001])

            // #when the replayed Space is taken for the fix, whose four keys are still going out
            _ = monitor.handleObserverTap(type: .keyDown, event: replayed[0])
            XCTAssertNil(monitor.handleAcceptTap(type: .keyDown, event: replayed[0]))
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))

            // #then the letter is still held: let go now it would reach the app before the
            // fix's Backspaces, which would take it and leave the slip's first letter
            XCTAssertEqual(replayed.count, 1)

            // #when the fix's keys have come through
            for stamp in [UInt64(5_010), 5_011, 5_012, 5_013] {
                _ = monitor.handleAcceptTap(type: .keyDown, event: try Self.ownKeyDown(timestamp: stamp))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))

            // #then the letter follows the fix
            XCTAssertEqual(replayed.map(\.timestamp), [5_001, 5_002])
        }
    }

    func test_replayedKeyThatNeverComesThroughTheTap_doesNotKeepTheRestWaitingForLong() throws {
        try runOnMainActor {
            // #given two keys held, and a first replay that never shows at the tap
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { false }
            var replayed: [CGEvent] = []
            monitor.replayHeldKeys = { keys, done in replayed += keys; done() }
            monitor.holdTypingWhileEditsDrain(ownKeyDowns: 0)
            for stamp in [UInt64(6_001), 6_002] {
                let key = try Self.keyDown(34, timestamp: stamp)
                _ = monitor.handleObserverTap(type: .keyDown, event: key)
                XCTAssertNil(monitor.handleAcceptTap(type: .keyDown, event: key))
            }

            // #when a quarter of a second has passed
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))

            // #then the second key has gone out all the same
            XCTAssertEqual(replayed.count, 2)
        }
    }

    /// Seen on screen with keys another program typed: replayed as copies, they lost the replay
    /// marker, were taken for new keys and held again, round and round. A replay is a new event
    /// made by Cotabby, which keeps its marker, and types what the held key typed.
    func test_replayOfAHeldKey_isANewMarkedEvent_typingTheSameCharacter() throws {
        // #given a key another program posted: Shift+a, typing `A`, marked as that program's own
        let held = try Self.keyDown(0, timestamp: 9_001)
        held.flags = .maskShift
        held.keyboardSetUnicodeString(stringLength: 1, unicodeString: [UniChar(65)])
        held.setIntegerValueField(.eventSourceUserData, value: 42)

        // #when it is made ready for replay
        let replay = try XCTUnwrap(HeldKeyReplayer.replay(of: held))

        // #then it carries Cotabby's replay marker, and the same key, modifiers and text
        XCTAssertEqual(replay.getIntegerValueField(.eventSourceUserData), InputMonitor.replayedEventUserData)
        XCTAssertEqual(replay.getIntegerValueField(.keyboardEventKeycode), 0)
        XCTAssertTrue(replay.flags.contains(.maskShift))
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        replay.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &characters)
        XCTAssertEqual(String(utf16CodeUnits: characters, count: length), "A")
    }

    func test_holdWithTheConsumingTapOff_doesNotWaitForKeysItWouldNeverSee() throws {
        try runOnMainActor {
            // #given no tap that could see Cotabby's keys go past
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { true }

            // #when an edit of three keys starts a hold
            monitor.holdTypingWhileEditsDrain(ownKeyDowns: 3)

            // #then none of them is waited for: the hold ends on the poster's clock alone
            XCTAssertEqual(monitor.ownKeyDownsStillToPass, 0)
        }
    }

    func test_tapSwitchedOffBySystem_stopsWaitingForTheEditsKeys() throws {
        try runOnMainActor {
            // #given a hold waiting for two of Cotabby's keys
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { false }
            monitor.holdTypingWhileEditsDrain(ownKeyDowns: 2)

            // #when macOS switches the tap off (keys go past it unseen meanwhile)
            _ = monitor.handleAcceptTap(type: .tapDisabledByTimeout, event: try Self.keyDown(0, timestamp: 3_010))

            // #then the hold no longer waits for keys it cannot count
            XCTAssertEqual(monitor.ownKeyDownsStillToPass, 0)
        }
    }

    func test_replayedKey_isActedOnAndDelivered() throws {
        try runOnMainActor {
            // #given a key that was held and is now coming through again, while a hold is still on
            let monitor = makeMonitor()
            monitor.isHoldingTyping = true
            var observed = 0
            monitor.onEvent = { _ in observed += 1; return true }
            let key = try Self.keyDown(34, timestamp: 1_002)
            key.setIntegerValueField(.eventSourceUserData, value: InputMonitor.replayedEventUserData)

            // #when it reaches both taps
            _ = monitor.handleObserverTap(type: .keyDown, event: key)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: key)

            // #then it is treated as the writer's typing and reaches the host
            XCTAssertEqual(observed, 1)
            XCTAssertNotNil(delivered)
        }
    }

    func test_keyTheAppAlreadyActedOn_isNotHeldWhenAHoldStartsRightAfter() throws {
        try runOnMainActor {
            // #given the observer acted on a key before any hold
            let monitor = makeMonitor()
            var observed = 0
            monitor.onEvent = { _ in observed += 1; return true }
            let key = try Self.keyDown(34, timestamp: 1_003)
            _ = monitor.handleObserverTap(type: .keyDown, event: key)

            // #when a hold starts before the active tap sees that same key
            monitor.isHoldingTyping = true
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: key)

            // #then it goes through once instead of being replayed and seen twice
            XCTAssertEqual(observed, 1)
            XCTAssertNotNil(delivered)
        }
    }

    func test_twoKeysActedOnBeforeAHold_areBothLetThrough() throws {
        try runOnMainActor {
            // #given the observer acted on a letter and then on the Tab after it, before the
            // active tap was handed either (the main thread was behind)
            let monitor = makeMonitor()
            var observed = 0
            monitor.onEvent = { _ in observed += 1; return true }
            let letter = try Self.keyDown(35, timestamp: 1_011)
            let tab = try Self.keyDown(48, timestamp: 1_012)
            _ = monitor.handleObserverTap(type: .keyDown, event: letter)
            _ = monitor.handleObserverTap(type: .keyDown, event: tab)

            // #when the Tab's pick has started a hold by the time the active tap sees the letter
            monitor.isHoldingTyping = true
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: letter)

            // #then the letter goes to the app now, before the pick's keys: held, it was typed
            // after the picked word
            XCTAssertNotNil(delivered)
            XCTAssertEqual(observed, 2)
        }
    }

    func test_keyHeldBeforeTheObserverSeesIt_isNotActedOn() throws {
        try runOnMainActor {
            // #given the active tap got the key first and held it
            let monitor = makeMonitor()
            monitor.isHoldingTyping = true
            var observed = 0
            monitor.onEvent = { _ in observed += 1; return true }
            let key = try Self.keyDown(34, timestamp: 1_004)
            XCTAssertNil(monitor.handleAcceptTap(type: .keyDown, event: key))

            // #when the observer sees it afterwards, even with the hold already over
            monitor.isHoldingTyping = false
            _ = monitor.handleObserverTap(type: .keyDown, event: key)

            // #then the app waits for the replay
            XCTAssertEqual(observed, 0)
        }
    }

    // MARK: - A spelling fix typed in place of the Space

    /// A monitor whose spelling side says `ready` when asked and counts the fixes it types.
    @MainActor
    private func makeFixingMonitor(ready: Bool, types: Bool = true) -> (monitor: InputMonitor, typed: () -> Int) {
        let monitor = makeMonitor()
        var typed = 0
        monitor.onEvent = { _ in true }
        monitor.fixInPlaceOfKey = FixInPlaceOfKey(mayComeAtNextKey: { false }, isReady: { ready }, type: { typed += 1; return types })
        return (monitor, { typed })
    }

    func test_spaceWithAFixReady_isKeptFromTheApp_andTheFixIsTypedOnce() throws {
        try runOnMainActor {
            // #given a fix ready in place of the space
            let (monitor, typed) = makeFixingMonitor(ready: true)
            let space = try Self.keyDown(49, timestamp: 2_001)

            // #when the space passes the observer and then the consuming tap
            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: space)

            // #then the app never gets the space and the fix is typed once
            XCTAssertNil(delivered)
            XCTAssertEqual(typed(), 1)
        }
    }

    func test_consumingTapHandedTheSpaceFirst_stillTypesTheFix() throws {
        try runOnMainActor {
            // #given the consuming tap's turn comes before the observer's
            let (monitor, typed) = makeFixingMonitor(ready: true)
            let space = try Self.keyDown(49, timestamp: 2_002)

            // #when it handles the key, and the observer sees it afterwards
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: space)
            _ = monitor.handleObserverTap(type: .keyDown, event: space)

            // #then the result is the same: one fix, no space for the app
            XCTAssertNil(delivered)
            XCTAssertEqual(typed(), 1)
        }
    }

    func test_nextKeyHeardBeforeTheSpacesTurn_waitsBehindTheFix_andTheFixIsStillTyped() throws {
        try runOnMainActor {
            // #given a fix ready in place of the space, and a consuming tap that is on
            let (monitor, typed) = makeFixingMonitor(ready: true)
            monitor.isConsumingTapOffOverride = { false }
            var replayed: [CGEvent] = []
            monitor.replayHeldKeys = { keys, _ in replayed += keys }
            var heard: [CGKeyCode] = []
            monitor.onEvent = { heard.append($0.keyCode); return true }
            let space = try Self.keyDown(49, timestamp: 2_101)
            let letter = try Self.keyDown(13, timestamp: 2_102)

            // #when the observer is handed the space and the next letter before the consuming
            // tap is handed the space, as after a main thread that was busy
            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            _ = monitor.handleObserverTap(type: .keyDown, event: letter)
            let spaceDelivered = monitor.handleAcceptTap(type: .keyDown, event: space)
            let letterDelivered = monitor.handleAcceptTap(type: .keyDown, event: letter)

            // #then the fix is typed in place of the space, and the letter is neither acted on
            // nor given to the app ahead of it: it is kept for replay
            XCTAssertNil(spaceDelivered)
            XCTAssertEqual(typed(), 1)
            XCTAssertNil(letterDelivered)
            XCTAssertEqual(heard, [49])
            XCTAssertTrue(monitor.isHoldingTyping)
        }
    }

    /// Seen on screen in a slow app: the fix could not be typed in place of the Space, the Space
    /// went to the app, and the letter held behind the fix was let go at once. The read then
    /// typed the fix by the usual route in the same instant, the letter landed before its
    /// Backspaces, and `configuraton f` became `cconfiguration ` with the `f` gone.
    func test_letterHeldBehindAFix_thatTheReadWillStillType_waitsForThatFix() throws {
        try runOnMainActor {
            // #given a fix ready in place of the Space that cannot be typed there, but that the
            // read of the field will still type
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { false }
            monitor.onEvent = { _ in true }
            var fixAwaitsTheRead = true
            monitor.fixInPlaceOfKey = FixInPlaceOfKey(
                mayComeAtNextKey: { false }, isReady: { true }, type: { false }, mayStillComeByTheRead: { fixAwaitsTheRead }
            )
            var replayed: [CGEvent] = []
            monitor.replayHeldKeys = { keys, done in replayed += keys; done() }
            let space = try Self.keyDown(49, timestamp: 9_101)
            let letter = try Self.keyDown(3, timestamp: 9_102)
            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            _ = monitor.handleObserverTap(type: .keyDown, event: letter)

            // #when the Space goes to the app, and the letter reaches the consuming tap
            XCTAssertNotNil(monitor.handleAcceptTap(type: .keyDown, event: space))
            XCTAssertNil(monitor.handleAcceptTap(type: .keyDown, event: letter))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))

            // #then the letter is still held
            XCTAssertTrue(replayed.isEmpty)

            // #when the read types the fix, and its keys come through
            fixAwaitsTheRead = false
            monitor.holdTypingWhileEditsDrain(ownKeyDowns: 2)
            for stamp in [UInt64(9_110), 9_111] {
                _ = monitor.handleAcceptTap(type: .keyDown, event: try Self.ownKeyDown(timestamp: stamp))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))

            // #then the letter follows the fix
            XCTAssertEqual(replayed.map(\.timestamp), [9_102])
        }
    }

    func test_letterHeldBehindAFix_thatWillNotComeAtAll_isLetGo() throws {
        try runOnMainActor {
            // #given a fix that is neither typed in place of the Space nor waiting for the read
            let monitor = makeMonitor()
            monitor.isConsumingTapOffOverride = { false }
            monitor.onEvent = { _ in true }
            monitor.fixInPlaceOfKey = FixInPlaceOfKey(mayComeAtNextKey: { false }, isReady: { true }, type: { false })
            var replayed: [CGEvent] = []
            monitor.replayHeldKeys = { keys, done in replayed += keys; done() }
            let space = try Self.keyDown(49, timestamp: 9_201)
            let letter = try Self.keyDown(3, timestamp: 9_202)
            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            _ = monitor.handleObserverTap(type: .keyDown, event: letter)

            // #when the Space goes to the app and the letter is held
            _ = monitor.handleAcceptTap(type: .keyDown, event: space)
            _ = monitor.handleAcceptTap(type: .keyDown, event: letter)
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))

            // #then the letter goes out straight away
            XCTAssertEqual(replayed.map(\.timestamp), [9_202])
        }
    }

    func test_backspaceOrTabHeardBeforeTheSpacesTurn_isActedOnAtOnce_notReplayedAfterTheFix() throws {
        try runOnMainActor {
            for (keyCode, flags) in [(51, CGEventFlags()), (48, CGEventFlags()), (18, CGEventFlags.maskAlternate)] {
                // #given a fix ready in place of the space, and a consuming tap that is on
                let (monitor, _) = makeFixingMonitor(ready: true)
                monitor.isConsumingTapOffOverride = { false }
                var heard: [CGKeyCode] = []
                monitor.onEvent = { heard.append($0.keyCode); return true }
                let next = try Self.keyDown(CGKeyCode(keyCode), timestamp: 2_122)
                next.flags = flags

                // #when the space and then a key that edits or picks are heard
                _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(49, timestamp: 2_121))
                _ = monitor.handleObserverTap(type: .keyDown, event: next)

                // #then that key is acted on now: after the fix it would cut the fixed word, or
                // pick from a strip the writer had not seen
                XCTAssertEqual(heard, [49, CGKeyCode(keyCode)])
                XCTAssertFalse(monitor.isHoldingTyping)
            }
        }
    }

    func test_nextKeyWithTheConsumingTapOff_isActedOnAsBefore() throws {
        try runOnMainActor {
            // #given a fix ready in place of the space, and no tap that could hold a key back
            let (monitor, _) = makeFixingMonitor(ready: true)
            monitor.isConsumingTapOffOverride = { true }
            var heard: [CGKeyCode] = []
            monitor.onEvent = { heard.append($0.keyCode); return true }

            // #when the space and the next letter are heard
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(49, timestamp: 2_111))
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(13, timestamp: 2_112))

            // #then both are acted on at once: nothing would ever collect a key left waiting
            XCTAssertEqual(heard, [49, 13])
            XCTAssertFalse(monitor.isHoldingTyping)
        }
    }

    func test_keyWithNoFixReady_goesToTheApp() throws {
        try runOnMainActor {
            let (monitor, typed) = makeFixingMonitor(ready: false)
            let space = try Self.keyDown(49, timestamp: 2_003)

            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: space)

            XCTAssertNotNil(delivered)
            XCTAssertEqual(typed(), 0)
        }
    }

    func test_fixThatCanNoLongerBeTyped_letsTheSpaceThrough() throws {
        try runOnMainActor {
            // #given a fix that was ready when the key was heard and cannot be typed any more
            let (monitor, typed) = makeFixingMonitor(ready: true, types: false)
            let space = try Self.keyDown(49, timestamp: 2_004)

            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: space)

            // #then the space reaches the app: a space is never lost to a fix that did not go out
            XCTAssertNotNil(delivered)
            XCTAssertEqual(typed(), 1)
        }
    }

    func test_fixReadyForOneKey_isNotTypedInPlaceOfAnother() throws {
        try runOnMainActor {
            // #given a fix ready for a space the consuming tap never got
            let (monitor, typed) = makeFixingMonitor(ready: true)
            let space = try Self.keyDown(49, timestamp: 2_005)
            _ = monitor.handleObserverTap(type: .keyDown, event: space)

            // #when another key reaches the consuming tap without having been heard as typing
            monitor.shouldProcessEventsProvider = { false }
            let other = try Self.keyDown(48, timestamp: 2_006)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: other)

            // #then that key is not taken for the fix
            XCTAssertNotNil(delivered)
            XCTAssertEqual(typed(), 0)
        }
    }

    func test_tabAPanelTook_isStillKeptFromTheApp_whenTheNextKeyWasHeardBeforeItsTurn() throws {
        try runOnMainActor {
            // #given a panel that takes Tab and nothing else, and a consuming tap that is on
            let (monitor, _) = makeFixingMonitor(ready: false)
            var isPanelUp = true
            monitor.emojiCaptureKeyDecider = { key in
                defer { isPanelUp = false }
                return key.keyCode == 48 && isPanelUp ? .consume : .notHandled
            }
            monitor.isConsumingTapOffOverride = { false }
            let tab = try Self.keyDown(48, timestamp: 2_131)
            let letter = try Self.keyDown(13, timestamp: 2_132)

            // #when the listening tap is handed Tab and the next letter before the consuming
            // tap is handed Tab (the panel has gone by the time it is)
            _ = monitor.handleObserverTap(type: .keyDown, event: tab)
            _ = monitor.handleObserverTap(type: .keyDown, event: letter)
            let tabDelivered = monitor.handleAcceptTap(type: .keyDown, event: tab)
            let letterDelivered = monitor.handleAcceptTap(type: .keyDown, event: letter)

            // #then the Tab is kept from the app, as the panel decided when it was heard, and
            // the letter goes through
            XCTAssertNil(tabDelivered)
            XCTAssertNotNil(letterDelivered)
        }
    }

    func test_keyAPanelTookWhileTheConsumingTapIsOff_isReportedAsHavingReachedTheApp() throws {
        try runOnMainActor {
            // #given a panel that takes the key, and a consuming tap macOS has switched off
            let (monitor, _) = makeFixingMonitor(ready: false)
            monitor.emojiCaptureKeyDecider = { _ in .consume }
            var isOff = true
            monitor.isConsumingTapOffOverride = { isOff }
            var reports = 0
            monitor.onClaimedKeyReachedTheApp = { _ in reports += 1 }

            // #when the key is heard, and then another once the tap is back on
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(48, timestamp: 2_101))
            isOff = false
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(48, timestamp: 2_102))

            // #then only the first is reported: the app has that key, whatever the panel decided
            XCTAssertEqual(reports, 1)
        }
    }

    func test_keyPressedBeforeTheTapCameBackOn_isReported_thoughTheTapIsOnWhenItIsHeard() throws {
        try runOnMainActor {
            // #given a panel that takes the key, and a tap that came back on a moment ago
            let (monitor, _) = makeFixingMonitor(ready: false)
            monitor.emojiCaptureKeyDecider = { _ in .consume }
            monitor.isConsumingTapOffOverride = { false }
            monitor.consumingTapOnSince = 5_000_000_000
            var reports = 0
            monitor.onClaimedKeyReachedTheApp = { _ in reports += 1 }

            // #when a key pressed before that is heard, and then one pressed after
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(48, timestamp: 4_990_000_000))
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(48, timestamp: 5_010_000_000))

            // #then only the first is reported: it went to the app while the tap was off
            XCTAssertEqual(reports, 1)
        }
    }

    func test_keyPressedBeforeTheTapWasMade_cannotBeTakenForAFix_thoughTheTapStandsWhenItIsHeard() throws {
        try runOnMainActor {
            // #given a tap that came on a moment ago, and a listener that asks at each key
            // whether that key can still be kept from the app
            let (monitor, _) = makeFixingMonitor(ready: false)
            monitor.isConsumingTapOffOverride = { false }
            monitor.consumingTapOnSince = 5_000_000_000
            var answers: [Bool] = []
            monitor.onEvent = { [unowned monitor] _ in
                answers.append(monitor.canConsumeKeysNow)
                return false
            }

            // #when a Space pressed before that is heard, and then one pressed after
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(49, timestamp: 4_990_000_000))
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(49, timestamp: 5_010_000_000))

            // #then only the second can be taken, and between keys the tap's own state answers
            XCTAssertEqual(answers, [false, true])
            XCTAssertTrue(monitor.canConsumeKeysNow)
        }
    }

    func test_spaceTheSwitchedOffTapIsHandedLate_isNotTakenForAFix() throws {
        try runOnMainActor {
            // #given a fix ready in place of the space, heard while the tap still read as on
            var isOff = false
            let (monitor, typed) = makeFixingMonitor(ready: true)
            monitor.isConsumingTapOffOverride = { isOff }
            let space = try Self.keyDown(49, timestamp: 2_201)
            _ = monitor.handleObserverTap(type: .keyDown, event: space)

            // #when macOS has switched the tap off by the time the tap is handed the space
            isOff = true
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: space)

            // #then the app has the space already: no fix is typed as if it had been kept back
            XCTAssertNotNil(delivered)
            XCTAssertEqual(typed(), 0)
        }
    }

    func test_keyTheSwitchedOffTapIsHandedDuringAnEdit_isHeardOnce_andNotReplayed() throws {
        try runOnMainActor {
            // #given an edit of Cotabby's going out, and a consuming tap macOS has switched off
            let (monitor, _) = makeFixingMonitor(ready: false)
            monitor.isHoldingTyping = true
            var isOff = false
            monitor.isConsumingTapOffOverride = { isOff }
            var replayed = 0
            monitor.replayHeldKeys = { keys, _ in replayed += keys.count }
            var heard: [CGKeyCode] = []
            monitor.onEvent = { heard.append($0.keyCode); return true }
            let letter = try Self.keyDown(13, timestamp: 2_202)

            // #when the observer leaves the letter for the consuming tap, which gets it too late
            _ = monitor.handleObserverTap(type: .keyDown, event: letter)
            isOff = true
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: letter)

            // #then the letter the app already typed is heard once and no copy is kept to replay
            XCTAssertNotNil(delivered)
            XCTAssertEqual(heard, [13])
            XCTAssertEqual(replayed, 0)
        }
    }

    func test_keyNoPanelTookWhileTheConsumingTapIsOff_isNotReported() throws {
        try runOnMainActor {
            // #given no panel wants the key, and a consuming tap that is off
            let (monitor, _) = makeFixingMonitor(ready: false)
            monitor.emojiCaptureKeyDecider = { _ in .notHandled }
            monitor.isConsumingTapOffOverride = { true }
            var reports = 0
            monitor.onClaimedKeyReachedTheApp = { _ in reports += 1 }

            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(34, timestamp: 2_103))

            // #then there is nothing to report: the key was the app's anyway
            XCTAssertEqual(reports, 0)
        }
    }

    func test_keyAPanelTook_isNotOfferedToSpelling() throws {
        try runOnMainActor {
            // #given a panel that takes the key, and a fix that says it is ready
            let (monitor, typed) = makeFixingMonitor(ready: true)
            monitor.emojiCaptureKeyDecider = { _ in .consume }
            let space = try Self.keyDown(49, timestamp: 2_007)

            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: space)

            // #then the panel's answer stands and no fix is typed on top of it
            XCTAssertNil(delivered)
            XCTAssertEqual(typed(), 0)
        }
    }

    func test_keyAPanelLetsThrough_isNotTakenForAFix() throws {
        try runOnMainActor {
            let (monitor, typed) = makeFixingMonitor(ready: true)
            monitor.emojiCaptureKeyDecider = { _ in .passThrough }
            let space = try Self.keyDown(49, timestamp: 2_008)

            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: space)

            XCTAssertNotNil(delivered)
            XCTAssertEqual(typed(), 0)
        }
    }

    func test_spaceHeldBackDuringAnEdit_isNotTakenUntilItIsReplayed() throws {
        try runOnMainActor {
            // #given an edit of Cotabby's still going out
            let (monitor, typed) = makeFixingMonitor(ready: true)
            monitor.isHoldingTyping = true
            let space = try Self.keyDown(49, timestamp: 2_009)

            // #when the space arrives
            _ = monitor.handleObserverTap(type: .keyDown, event: space)
            let delivered = monitor.handleAcceptTap(type: .keyDown, event: space)

            // #then it is held for replay like any key, and no fix is typed into the running edit
            XCTAssertNil(delivered)
            XCTAssertEqual(typed(), 0)
        }
    }

    /// A monitor without the permission to install taps, so asking for one installs nothing.
    @MainActor
    private func makeTaplessMonitor(wordInProgress: @escaping @MainActor () -> Bool) -> InputMonitor {
        let monitor = InputMonitor(permissionProvider: { false }, suppressionController: InputSuppressionController())
        Self.retainedMonitors.append(monitor)
        monitor.onEvent = { _ in true }
        monitor.fixInPlaceOfKey = FixInPlaceOfKey(mayComeAtNextKey: wordInProgress, isReady: { false }, type: { false })
        return monitor
    }

    func test_wordBeingTyped_keepsTheConsumingTapWanted_forTheSpaceThatMayFollow() throws {
        try runOnMainActor {
            // #given a writer in the middle of a word that may be fixed at its space
            let monitor = makeTaplessMonitor { true }

            // #when a letter is heard
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(34, timestamp: 3_001))

            // #then the consuming tap is wanted, whether or not a panel is up
            XCTAssertTrue(monitor.fixInterceptionActive)
        }
    }

    func test_wordFinished_theTapIsNoLongerWantedForIt() throws {
        try runOnMainActor {
            // #given a word in progress
            var inWord = true
            let monitor = makeTaplessMonitor { inWord }
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(34, timestamp: 3_002))

            // #when the next key ends it
            inWord = false
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(49, timestamp: 3_003))

            // #then nothing keeps the tap for spelling
            XCTAssertFalse(monitor.fixInterceptionActive)
        }
    }

    func test_keyInAnAppCotabbyLeavesAlone_dropsTheTapKeptForAWord() throws {
        try runOnMainActor {
            // #given a word in progress in one app
            let monitor = makeTaplessMonitor { true }
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(34, timestamp: 3_004))

            // #when the next key is typed where Cotabby does not act
            monitor.shouldProcessEventsProvider = { false }
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(34, timestamp: 3_005))

            // #then no consuming tap is kept waiting in that app
            XCTAssertFalse(monitor.fixInterceptionActive)
        }
    }

    private static func keyDown(_ keyCode: CGKeyCode, timestamp: UInt64) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
        event.timestamp = timestamp
        return event
    }

    /// The copy of a held key that is posted when the hold ends: same stamp, marked as a replay.
    private static func replay(of event: CGEvent) throws -> CGEvent {
        let copy = try XCTUnwrap(event.copy())
        copy.setIntegerValueField(.eventSourceUserData, value: InputMonitor.replayedEventUserData)
        return copy
    }

    /// A key-down carrying the marker every key Cotabby posts carries.
    private static func ownKeyDown(timestamp: UInt64) throws -> CGEvent {
        let event = try keyDown(51, timestamp: timestamp)
        event.setIntegerValueField(.eventSourceUserData, value: InputSuppressionController.syntheticEventUserData)
        return event
    }

    func test_observerTapForwardsPointerLocationWithoutConsumingIt() {
        runOnMainActor {
            let monitor = makeMonitor()
            var observedPoint: CGPoint?
            monitor.onPointerDown = { observedPoint = $0 }

            monitor.handleObserverPointerDown(at: CGPoint(x: 321, y: 654))

            XCTAssertEqual(observedPoint, CGPoint(x: 321, y: 654))
        }
    }

    func test_observerTapIgnoresPrimaryAcceptKeyWhenConsumingTapOwnsIt() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.isAcceptTapOwningAcceptKeys = true
            var observedKinds: [CapturedInputEvent.Kind] = []
            monitor.onEvent = { event in
                observedKinds.append(event.kind)
                return true
            }

            let capturedEvent = monitor.handleObserverKeyDown(InputMonitorKeyEvent(keyCode: 48))

            XCTAssertNil(capturedEvent)
            XCTAssertTrue(observedKinds.isEmpty)
        }
    }

    /// Regression: while an emoji `:query` capture is open, the observer must keep routing the accept
    /// key (Tab) to `onEvent` even when a ghost suggestion is concurrently visible (which sets
    /// `isAcceptTapOwningAcceptKeys`). The emoji commit fires from this observer pass; suppressing the
    /// key here let a late async suggestion steal the first Tab, so the emoji never landed on the first
    /// try and only worked once the suggestion had cleared.
    func test_observerTapRoutesAcceptKeyToEmojiObserverWhileCapturingDespiteVisibleSuggestion() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.acceptanceBindingProvider = { (48, []) }   // Tab is the word-accept key
            // Stage both conditions: a visible suggestion owns the accept key, AND an emoji capture is
            // open. (Set after the capture flag because `setCaptureInterceptionActive` recomputes
            // ownership; we stage it directly to avoid installing real CGEvent taps in the test host.)
            monitor.captureInterceptionActive = true
            monitor.isAcceptTapOwningAcceptKeys = true
            var observedKinds: [CapturedInputEvent.Kind] = []
            monitor.onEvent = { event in
                observedKinds.append(event.kind)
                return false
            }

            let capturedEvent = monitor.handleObserverKeyDown(InputMonitorKeyEvent(keyCode: 48))

            // The key must reach the emoji observer and must NOT be classified as acceptance.
            XCTAssertNotNil(capturedEvent)
            XCTAssertNotEqual(capturedEvent?.kind, .acceptance)
            XCTAssertEqual(observedKinds.count, 1)
            XCTAssertNotEqual(observedKinds.first, .acceptance)
        }
    }

    func test_observerTapIgnoresFullAcceptKeyWhenConsumingTapOwnsIt() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.isAcceptTapOwningAcceptKeys = true
            monitor.fullAcceptanceBindingProvider = { (50, []) }
            var observedKinds: [CapturedInputEvent.Kind] = []
            monitor.onEvent = { event in
                observedKinds.append(event.kind)
                return true
            }

            let capturedEvent = monitor.handleObserverKeyDown(InputMonitorKeyEvent(keyCode: 50))

            XCTAssertNil(capturedEvent)
            XCTAssertTrue(observedKinds.isEmpty)
        }
    }

    func test_observerTapTreatsBarePrintableAcceptKeyAsTypingWhenConsumingTapIsInactive() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.acceptanceBindingProvider = { (0, []) }
            var observedKinds: [CapturedInputEvent.Kind] = []
            monitor.onEvent = { event in
                observedKinds.append(event.kind)
                return false
            }

            let capturedEvent = monitor.handleObserverKeyDown(
                InputMonitorKeyEvent(keyCode: 0, characters: "a")
            )

            XCTAssertEqual(capturedEvent?.kind, .textMutation)
            XCTAssertEqual(observedKinds, [.textMutation])
        }
    }

    func test_acceptTapConsumesOriginalKeyWhenCoordinatorAccepts() {
        runOnMainActor {
            let monitor = makeMonitor()
            var observedKinds: [CapturedInputEvent.Kind] = []
            monitor.shouldConsumeAcceptKeyProvider = { true }
            monitor.onEvent = { event in
                observedKinds.append(event.kind)
                return true
            }

            let decision = monitor.handleAcceptKeyDown(InputMonitorKeyEvent(keyCode: 48))

            XCTAssertEqual(decision, .consume)
            XCTAssertEqual(observedKinds, [.acceptance])
        }
    }

    func test_acceptTapPassesOriginalKeyThroughWhenCoordinatorDeclines() {
        runOnMainActor {
            let monitor = makeMonitor()
            var observedKinds: [CapturedInputEvent.Kind] = []
            monitor.shouldConsumeAcceptKeyProvider = { true }
            monitor.onEvent = { event in
                observedKinds.append(event.kind)
                return false
            }

            let decision = monitor.handleAcceptKeyDown(InputMonitorKeyEvent(keyCode: 48))

            XCTAssertEqual(decision, .passThrough)
            XCTAssertEqual(observedKinds, [.acceptance])
        }
    }

    func test_acceptTapPassesOriginalKeyThroughWhenPreflightFails() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.shouldConsumeAcceptKeyProvider = { false }
            monitor.onEvent = { _ in
                XCTFail("Stale accept taps should not invoke coordinator acceptance.")
                return true
            }

            let decision = monitor.handleAcceptKeyDown(InputMonitorKeyEvent(keyCode: 48))

            XCTAssertEqual(decision, .passThrough)
        }
    }

    func test_acceptTapConsumesBarePrintableBoundKeyWhenCoordinatorAccepts() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.acceptanceBindingProvider = { (0, []) }
            var observedKinds: [CapturedInputEvent.Kind] = []
            monitor.shouldConsumeAcceptKeyProvider = { true }
            monitor.onEvent = { event in
                observedKinds.append(event.kind)
                return true
            }

            let decision = monitor.handleAcceptKeyDown(InputMonitorKeyEvent(keyCode: 0))

            XCTAssertEqual(decision, .consume)
            XCTAssertEqual(observedKinds, [.acceptance])
        }
    }

    func test_acceptTapPassesBarePrintableBoundKeyThroughWhenNoVisibleSuggestionExists() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.acceptanceBindingProvider = { (0, []) }
            monitor.shouldConsumeAcceptKeyProvider = { false }
            monitor.onEvent = { _ in
                XCTFail("Bare printable shortcuts should only route into acceptance for visible suggestions.")
                return true
            }

            let decision = monitor.handleAcceptKeyDown(InputMonitorKeyEvent(keyCode: 0))

            XCTAssertEqual(decision, .passThrough)
        }
    }

    // MARK: - Emoji capture decider

    func test_emojiDecider_consumeTakesPrecedenceOverAcceptLogic() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.emojiCaptureKeyDecider = { _ in .consume }
            monitor.shouldConsumeAcceptKeyProvider = { false }
            monitor.onEvent = { _ in
                XCTFail("Emoji capture should resolve the key before the accept-key path runs.")
                return true
            }

            // Down arrow (125) is not an accept key, yet the emoji decider consumes it during capture.
            let decision = monitor.resolveAcceptKeyDown(InputMonitorKeyEvent(keyCode: 125))

            XCTAssertEqual(decision, .consume)
        }
    }

    func test_decisionTakenWhenTheKeyWasHeard_isUsed_evenIfThePanelHasForgottenSince() {
        runOnMainActor {
            // #given a panel that claimed Tab when it heard the key and has come down since, so
            // asked again it would say the key is not its own
            let monitor = makeMonitor()
            monitor.emojiCaptureKeyDecider = { _ in .notHandled }
            monitor.shouldConsumeAcceptKeyProvider = { false }

            // #when the consuming tap resolves the key with the answer taken at the time
            let decision = monitor.resolveAcceptKeyDown(InputMonitorKeyEvent(keyCode: 48), captureDecision: .consume)

            // #then Tab is taken from the app
            XCTAssertEqual(decision, .consume)
        }
    }

    func test_keyWaitingTime_isMeasuredFromTheEventsOwnTimestamp() {
        // #given an event made 250 ms ago
        let now: UInt64 = 5_000_000_000

        XCTAssertEqual(InputMonitor.millisecondsWaited(since: now - 250_000_000, now: now), 250)
    }

    func test_timestampFromAnotherClock_countsAsNoWait() {
        let now: UInt64 = 5_000_000_000

        XCTAssertEqual(InputMonitor.millisecondsWaited(since: 0, now: now), 0)
        XCTAssertEqual(InputMonitor.millisecondsWaited(since: now + 1_000, now: now), 0)
        XCTAssertEqual(InputMonitor.millisecondsWaited(since: 1, now: 60_000_000_000), 0)
    }

    func test_emojiDecider_passThroughTakesPrecedenceOverAcceptKey() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.emojiCaptureKeyDecider = { _ in .passThrough }
            // The accept key (48) would normally consume, but the emoji decider lets it through.
            monitor.shouldConsumeAcceptKeyProvider = { true }
            monitor.onEvent = { _ in true }

            let decision = monitor.resolveAcceptKeyDown(InputMonitorKeyEvent(keyCode: 48))

            XCTAssertEqual(decision, .passThrough)
        }
    }

    func test_emojiDecider_notHandledFallsThroughToAcceptLogic() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.emojiCaptureKeyDecider = { _ in .notHandled }
            var observedKinds: [CapturedInputEvent.Kind] = []
            monitor.shouldConsumeAcceptKeyProvider = { true }
            monitor.onEvent = { event in
                observedKinds.append(event.kind)
                return true
            }

            let decision = monitor.resolveAcceptKeyDown(InputMonitorKeyEvent(keyCode: 48))

            XCTAssertEqual(decision, .consume)
            XCTAssertEqual(observedKinds, [.acceptance], "Accept-key path still runs when no capture is active")
        }
    }

    func test_noEmojiDecider_usesAcceptLogicUnchanged() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.shouldConsumeAcceptKeyProvider = { true }
            monitor.onEvent = { _ in true }

            let decision = monitor.resolveAcceptKeyDown(InputMonitorKeyEvent(keyCode: 48))

            XCTAssertEqual(decision, .consume)
        }
    }

    func test_isWordAcceptKey_matchesOnlyTheConfiguredWordAcceptBinding() {
        runOnMainActor {
            let monitor = makeMonitor()
            monitor.acceptanceBindingProvider = { (48, []) }          // Tab is the word-accept key
            monitor.fullAcceptanceBindingProvider = { (50, []) }      // backtick is full-accept

            XCTAssertTrue(monitor.isWordAcceptKey(InputMonitorKeyEvent(keyCode: 48)))
            XCTAssertFalse(
                monitor.isWordAcceptKey(InputMonitorKeyEvent(keyCode: 50)),
                "The full-accept key must not count as the word-accept key."
            )
            XCTAssertFalse(
                monitor.isWordAcceptKey(InputMonitorKeyEvent(keyCode: 36)),
                "Return must not count as the word-accept key."
            )
        }
    }

    @MainActor
    private func makeMonitor() -> InputMonitor {
        let monitor = InputMonitor(
            permissionProvider: { true },
            suppressionController: InputSuppressionController()
        )
        Self.retainedMonitors.append(monitor)
        return monitor
    }
}

private func runOnMainActor<Result>(
    _ body: @MainActor () throws -> Result
) rethrows -> Result {
    if Thread.isMainThread {
        return try MainActor.assumeIsolated(body)
    }

    return try DispatchQueue.main.sync {
        try MainActor.assumeIsolated(body)
    }
}
