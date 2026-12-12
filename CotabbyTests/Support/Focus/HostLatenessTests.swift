import XCTest
@testable import Cotabby

/// Locks down what counts as an app that is slow to show keys.
final class HostLatenessTests: XCTestCase {
    private let chat = "com.example.chat"

    func test_appThatShowsKeysPromptly_isNotLate() {
        var lateness = HostLateness()
        for _ in 0..<10 { lateness.note(publishedAfter: 25, inApp: chat) }

        XCTAssertFalse(lateness.isLate(inApp: chat, lastReadMilliseconds: 2))
    }

    func test_oneLateKeyInAQuickApp_doesNotMakeItLate() {
        // #given a quick app with one key that took 100 ms
        var lateness = HostLateness()
        for _ in 0..<10 { lateness.note(publishedAfter: 25, inApp: chat) }
        lateness.note(publishedAfter: 100, inApp: chat)

        XCTAssertFalse(lateness.isLate(inApp: chat, lastReadMilliseconds: 2))
    }

    func test_keysCutShortByTheNextKey_whileStillUnshown_makeAnAppLate() {
        // #given an app whose only measured keys were the quick ones, and a writer whose next
        // key keeps arriving before the one before it has shown
        var lateness = HostLateness()
        for _ in 0..<3 { lateness.note(publishedAfter: 30, inApp: chat) }
        for _ in 0..<3 { lateness.note(stillUnshownAfter: 120, inApp: chat) }

        // #then the app is late: each of those keys took at least that long
        XCTAssertTrue(lateness.isLate(inApp: chat, lastReadMilliseconds: 2))
    }

    func test_oneKeyCutShort_inAnAppNotMeasuredYet_doesNotMakeItLate() {
        // #given an app with no key measured, and one key the next key cut short
        var lateness = HostLateness()
        lateness.note(stillUnshownAfter: 150, inApp: chat)

        // #then nothing is concluded from it
        XCTAssertFalse(lateness.isLate(inApp: chat, lastReadMilliseconds: 2))
    }

    func test_keyStillUnshownAfterLessThanTheAppIsKnownToTake_saysNothing() {
        // #given a late app, and keys cut short sooner than it is known to take
        var lateness = HostLateness()
        for _ in 0..<3 { lateness.note(publishedAfter: 180, inApp: chat) }
        for _ in 0..<10 { lateness.note(stillUnshownAfter: 40, inApp: chat) }

        // #then it is still late: a lower bound below the known delay is no measurement
        XCTAssertTrue(lateness.isLate(inApp: chat, lastReadMilliseconds: 2))
    }

    func test_appThatKeepsShowingKeysLate_isLate() {
        var lateness = HostLateness()
        for _ in 0..<3 { lateness.note(publishedAfter: 180, inApp: chat) }

        XCTAssertTrue(lateness.isLate(inApp: chat, lastReadMilliseconds: 2))
    }

    func test_latenessBelongsToOneApp() {
        // #given a late chat app
        var lateness = HostLateness()
        for _ in 0..<3 { lateness.note(publishedAfter: 180, inApp: chat) }

        // #then another app is not late because of it
        XCTAssertFalse(lateness.isLate(inApp: "com.example.notes", lastReadMilliseconds: 2))
    }

    func test_slowRead_makesAnyAppLate() {
        let lateness = HostLateness()

        XCTAssertTrue(lateness.isLate(inApp: chat, lastReadMilliseconds: 95))
    }
}
