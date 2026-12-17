import AppKit
import ApplicationServices
import ObjectiveC
import XCTest
@testable import Cotabby

/// An app with any bundle id, answered by this process: the enabler and the resolver take their
/// application from outside, so no other app is needed.
private final class StandInApplication: NSRunningApplication, @unchecked Sendable {
    let id: String
    let pid: pid_t
    init(id: String, pid: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.id = id
        self.pid = pid
        super.init()
    }
    override var bundleIdentifier: String? { id }
    override var processIdentifier: pid_t { pid }
    override var localizedName: String? { "Stand-in" }
}

/// Electron apps build no Accessibility tree until they are asked for one. One that answers the
/// request with "unsupported" may have taken it all the same, or may take the next.
@MainActor
final class ChromiumAccessibilityEnablerTests: XCTestCase {
    private static var refusals = 0
    private static var writes = 0

    /// Makes this process answer `AXManualAccessibility` like an app that refuses it `refusals`
    /// times and then takes it.
    private static let installAnswer: Void = {
        let cls: AnyClass = object_getClass(NSApp)!
        let names = Selector(("accessibilityAttributeNames"))
        let settable = Selector(("accessibilityIsAttributeSettable:"))
        let set = Selector(("accessibilitySetValue:forAttribute:"))
        typealias Names = @convention(c) (AnyObject, Selector) -> NSArray
        typealias Settable = @convention(c) (AnyObject, Selector, NSString) -> Bool
        typealias SetValue = @convention(c) (AnyObject, Selector, AnyObject?, NSString) -> Void
        let oldNames = unsafeBitCast(class_getMethodImplementation(cls, names)!, to: Names.self)
        let oldSettable = unsafeBitCast(class_getMethodImplementation(cls, settable)!, to: Settable.self)
        let oldSet = unsafeBitCast(class_getMethodImplementation(cls, set)!, to: SetValue.self)
        func replace(_ selector: Selector, _ block: Any) {
            let types = method_getTypeEncoding(class_getInstanceMethod(cls, selector)!)
            class_replaceMethod(cls, selector, imp_implementationWithBlock(block), types)
        }
        let newNames: @convention(block) (AnyObject) -> NSArray = { me in
            let base = oldNames(me, names)
            return ChromiumAccessibilityEnablerTests.refusals > 0 ? base : base.adding("AXManualAccessibility") as NSArray
        }
        let newSettable: @convention(block) (AnyObject, NSString) -> Bool = { me, attribute in
            guard attribute == "AXManualAccessibility" else { return oldSettable(me, settable, attribute) }
            return ChromiumAccessibilityEnablerTests.refusals == 0
        }
        let newSet: @convention(block) (AnyObject, AnyObject?, NSString) -> Void = { me, value, attribute in
            if attribute == "AXManualAccessibility" { ChromiumAccessibilityEnablerTests.writes += 1 }
            guard attribute == "AXManualAccessibility", ChromiumAccessibilityEnablerTests.refusals == 0 else {
                return oldSet(me, set, value, attribute)
            }
        }
        replace(names, newNames)
        replace(settable, newSettable)
        replace(set, newSet)
    }()

    func test_anAppThatAnswersUnsupported_isAskedOncePerVisit_andAgainAtEveryReturn() {
        // #given an app that refuses the request, polled while it stays in front
        _ = Self.installAnswer
        let enabler = ChromiumAccessibilityEnabler()
        let chat = StandInApplication(id: "com.openai.codex")
        let other = StandInApplication(id: "com.apple.finder", pid: 1)
        (Self.refusals, Self.writes) = (1_000, 0)
        for _ in 0..<100 { enabler.primeIfNeeded(application: chat) }
        XCTAssertEqual(Self.writes, 1)

        // #when the writer leaves it and comes back ten times
        for _ in 0..<10 {
            enabler.primeIfNeeded(application: other)
            enabler.primeIfNeeded(application: chat)
        }

        // #then it is asked again each time
        XCTAssertEqual(Self.writes, 11)
    }
}
