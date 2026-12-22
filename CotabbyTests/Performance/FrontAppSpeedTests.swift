import AppKit
import ApplicationServices
import XCTest
@testable import Cotabby

@MainActor
final class FrontAppSpeedTests: XCTestCase {
    func test_speed_appInFrontPerKey() {
        let record = FrontmostAppRecord()
        var asked: String?
        var kept: String?
        SpeedMeasure.reportSpaced("appInFront.asked") { asked = CotabbyAppEnvironment.appInFront() }
        SpeedMeasure.reportSpaced("appInFront.kept") { kept = record.bundleIdentifier }
        XCTAssertEqual(asked, kept)
    }

    func test_theKeptFrontApp_followsTheActivationNotices() {
        // #given a record seeded with the app in front
        let center = NotificationCenter()
        let record = FrontmostAppRecord(center: center, frontmost: "com.example.before")
        XCTAssertEqual(record.bundleIdentifier, "com.example.before")

        // #when another app is activated
        center.post(
            name: NSWorkspace.didActivateApplicationNotification, object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])

        // #then it is the one named
        XCTAssertEqual(record.bundleIdentifier, NSRunningApplication.current.bundleIdentifier)
    }

    func test_speed_identityPerFieldRead() throws {
        let finder = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let element = AXUIElementCreateApplication(finder.processIdentifier)
        let cache = ApplicationIdentityCache()
        var asked: ApplicationIdentity?
        var kept: ApplicationIdentity?
        SpeedMeasure.reportSpaced("identity.asked") {
            asked = AXHelper.owningApplication(of: element).map { ApplicationIdentity($0) }
        }
        SpeedMeasure.reportSpaced("identity.kept") { kept = cache.owner(of: element) }
        XCTAssertEqual(asked, ApplicationIdentity(finder))
        XCTAssertEqual(kept, asked)
    }

    func test_aProcessThatIsNotThere_hasNoIdentity() {
        let cache = ApplicationIdentityCache()
        XCTAssertNil(cache.identity(ofProcess: 99_999_999))
        XCTAssertEqual(
            cache.identity(ofProcess: ProcessInfo.processInfo.processIdentifier), ApplicationIdentity(NSRunningApplication.current))
    }
}
