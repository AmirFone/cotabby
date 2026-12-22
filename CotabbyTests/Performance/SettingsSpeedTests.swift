import XCTest
@testable import Cotabby

@MainActor
final class SettingsSpeedTests: XCTestCase {
    func test_speed_isStripEnabled() {
        let suiteName = "cotabby.test.settingsSpeed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
        var viaSnapshot = false
        var viaProperty = false

        SpeedMeasure.report("isEnabled.snapshot", calls: 20_000) {
            viaSnapshot = settings.snapshot.isGloballyEnabled && WordPredictionController.isEnabledInDefaults
        }
        SpeedMeasure.report("isEnabled.property", calls: 20_000) {
            viaProperty = settings.isGloballyEnabled && WordPredictionController.isEnabledInDefaults
        }
        XCTAssertEqual(viaSnapshot, viaProperty)
        for enabled in [false, true] {
            settings.setGloballyEnabled(enabled)
            XCTAssertEqual(settings.snapshot.isGloballyEnabled, settings.isGloballyEnabled)
        }
    }
}
