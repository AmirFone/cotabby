import Combine
import XCTest
@testable import Cotabby

/// What the keyboard taps do when the system has a tap switched off, and how the toggle shortcut
/// follows the setting. Separate from `InputMonitorTests`, whose helpers are private to it.
final class InputMonitorTapStateTests: XCTestCase {
    /// XCTest's app-host memory checker can deallocate `@MainActor` service objects outside the
    /// executor context Swift expects, so the monitors live for the whole test process.
    @MainActor private static var retainedMonitors: [InputMonitor] = []

    @MainActor
    private func makeMonitor() -> InputMonitor {
        let monitor = InputMonitor(
            permissionProvider: { true },
            suppressionController: InputSuppressionController()
        )
        Self.retainedMonitors.append(monitor)
        return monitor
    }

    private static func keyDown(_ keyCode: CGKeyCode, timestamp: UInt64) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
        event.timestamp = timestamp
        return event
    }

    // MARK: - A key pressed while the consuming tap is off during a hold

    func test_keyPressedDuringAHoldWhileTheConsumingTapIsOff_isHeardAtOnce() throws {
        try runOnMain {
            // #given an edit of Cotabby's going out and a consuming tap macOS has switched off
            let monitor = makeMonitor()
            monitor.isHoldingTyping = true
            monitor.isConsumingTapOffOverride = { true }
            var heard: [CGKeyCode] = []
            monitor.onEvent = { heard.append($0.keyCode); return true }

            // #when the writer's letter reaches the listening tap (the app already has it)
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(13, timestamp: 9_001))

            // #then it is heard now, not left for a tap that will never be handed it
            XCTAssertEqual(heard, [13])
        }
    }

    func test_keyPressedDuringAHoldWhileTheConsumingTapIsOn_isStillLeftForTheTap() throws {
        try runOnMain {
            // #given the same hold with a working consuming tap
            let monitor = makeMonitor()
            monitor.isHoldingTyping = true
            monitor.isConsumingTapOffOverride = { false }
            var heard = 0
            monitor.onEvent = { _ in heard += 1; return true }

            // #when the letter reaches the listening tap
            _ = monitor.handleObserverTap(type: .keyDown, event: try Self.keyDown(13, timestamp: 9_002))

            // #then it waits for its replay
            XCTAssertEqual(heard, 0)
        }
    }

    // MARK: - The toggle shortcut

    func test_toggleShortcutSetAfterLaunchingWithNone_getsItsTap() throws {
        try runOnMain {
            // #given a launch with no toggle shortcut, and the tap wired to the setting as the app does
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "InputMonitorTapStateTests.\(UUID().uuidString)"))
            let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
            settings.clearGlobalToggleKey()
            let monitor = makeMonitor()
            monitor.globalToggleKeyCodeProvider = { settings.globalToggleKeyCode }
            var subscription: AnyCancellable? = monitor.followGlobalToggleKey(settings.$globalToggleKeyCode)
            defer { subscription = nil }

            // #when the writer records a shortcut
            settings.setGlobalToggleKey(keyCode: 17, modifiers: [.control, .option], label: "⌃⌥T")

            // #then the monitor wants its tap
            XCTAssertTrue(monitor.isToggleTapWanted)
        }
    }

    func test_toggleShortcutHeldPastTheKeyRepeatDelay_flipsOnce() throws {
        try runOnMain {
            // #given a bound toggle shortcut
            let monitor = makeMonitor()
            monitor.globalToggleKeyCodeProvider = { 8 }
            monitor.globalToggleKeyModifiersProvider = { [.control, .option] }
            var flips = 0
            monitor.onGlobalToggleHotkey = { flips += 1 }

            // #when the chord is pressed and the system then repeats it twice
            for repeatField in [0, 1, 1] as [Int64] {
                let key = try Self.keyDown(8, timestamp: 9_100)
                key.flags = [.maskControl, .maskAlternate]
                key.setIntegerValueField(.keyboardEventAutorepeat, value: repeatField)
                XCTAssertNil(monitor.handleToggleTap(type: .keyDown, event: key))
            }

            // #then Cotabby flipped once
            XCTAssertEqual(flips, 1)
        }
    }

    private func runOnMain<Result>(_ body: @MainActor () throws -> Result) rethrows -> Result {
        if Thread.isMainThread { return try MainActor.assumeIsolated(body) }
        return try DispatchQueue.main.sync { try MainActor.assumeIsolated(body) }
    }
}
