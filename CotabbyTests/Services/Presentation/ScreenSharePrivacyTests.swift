import AppKit
import XCTest
@testable import Cotabby

/// Cotabby's panels are kept out of screen sharing by one window flag. These lock down that the
/// flag follows the setting: on unless turned off, applied to a panel the moment it is handed
/// over, and changed on every panel when the writer flips the switch.
@MainActor
final class ScreenSharePrivacyTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "cotabby-screen-share-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    func test_withNothingChosen_panelsAreHidden() {
        // #given a writer who has never touched the switch
        let privacy = ScreenSharePrivacy(defaults: defaults)
        let window = makeWindow()

        // #when a panel is handed over
        privacy.protect(window)

        // #then other processes cannot read its picture
        XCTAssertTrue(privacy.hidesPanels)
        XCTAssertEqual(window.sharingType, .none)
    }

    func test_switchedOff_panelsCanBeCapturedLikeAnyWindow() {
        // #given the switch turned off before the app built its panels
        defaults.set(false, forKey: ScreenSharePrivacy.defaultsKey)
        let privacy = ScreenSharePrivacy(defaults: defaults)
        let window = makeWindow()

        privacy.protect(window)

        XCTAssertEqual(window.sharingType, .readOnly)
    }

    func test_flippingTheSwitch_changesEveryPanelAlreadyBuilt() {
        // #given two panels built while hiding was on
        let privacy = ScreenSharePrivacy(defaults: defaults)
        let first = makeWindow()
        let second = makeWindow()
        privacy.protect(first)
        privacy.protect(second)

        // #when the writer turns hiding off, to take a screenshot that shows the strip
        defaults.set(false, forKey: ScreenSharePrivacy.defaultsKey)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // #then both can be captured
        XCTAssertEqual(first.sharingType, .readOnly)
        XCTAssertEqual(second.sharingType, .readOnly)

        // #when it is turned back on
        defaults.set(true, forKey: ScreenSharePrivacy.defaultsKey)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // #then both are hidden again
        XCTAssertEqual(first.sharingType, .none)
        XCTAssertEqual(second.sharingType, .none)
    }

    func test_anotherSettingChanging_leavesThePanelsAsTheyAre() {
        let privacy = ScreenSharePrivacy(defaults: defaults)
        let window = makeWindow()
        privacy.protect(window)

        defaults.set(true, forKey: "someOtherSetting")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(window.sharingType, .none)
    }
}
