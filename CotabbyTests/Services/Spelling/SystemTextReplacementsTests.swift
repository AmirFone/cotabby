import XCTest
@testable import Cotabby

/// The writer's macOS text replacements, as Cotabby reads them.
final class SystemTextReplacementsTests: XCTestCase {
    func test_shortcuts_areTheOnesSwitchedOn_inLowercase() throws {
        // #given the list as macOS stores it: one shortcut on, one with no switch recorded, one off
        let suite = "SystemTextReplacementsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set([
            ["on": 1, "replace": "omw", "with": "On my way!"],
            ["replace": "Brb", "with": "be right back"],
            ["on": 0, "replace": "ty", "with": "thank you"],
        ], forKey: SystemTextReplacements.defaultsKey)

        // #then only the live ones are kept, and none of what they expand to
        XCTAssertEqual(SystemTextReplacements.shortcuts(in: defaults), ["omw", "brb"])
    }

    func test_shortcuts_withAnEmptyList_areNone() throws {
        // #given a writer who deleted every replacement (a suite with no list of its own would
        // read this Mac's real one, which every app's settings see through to)
        let suite = "SystemTextReplacementsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set([[String: Any]](), forKey: SystemTextReplacements.defaultsKey)

        XCTAssertTrue(SystemTextReplacements.shortcuts(in: defaults).isEmpty)
    }
}
