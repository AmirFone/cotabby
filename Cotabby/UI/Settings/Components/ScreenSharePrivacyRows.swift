import SwiftUI

/// File overview:
/// The two Appearance rows for hiding Cotabby's panels from screen sharing: the switch, and a
/// button that tests on this Mac whether the hiding works (`ScreenShareVisibilityCheck`).
///
/// They sit in a view of their own because the switch alone would promise more than the app can
/// know. Whether macOS leaves a hidden window out of a capture depends on its version, so the row
/// that offers the switch also offers the proof, and the wording of both is kept in one place.
/// Built from the same rows as the rest of the pane; it owns no styling.
struct ScreenSharePrivacyRows: View {
    /// `@AppStorage` reads and writes one UserDefaults key and redraws the view when it changes;
    /// `ScreenSharePrivacy` hears the same write and applies it to the panels.
    @AppStorage(ScreenSharePrivacy.defaultsKey) private var hidesPanels = true
    @State private var result: String?
    @State private var isChecking = false

    var body: some View {
        Toggle(isOn: $hidesPanels) {
            SettingsRowLabel(
                title: "Hide From Screen Sharing",
                description: "Keep the word strip, the spelling bar and Cotabby's other pop-ups out of what others " +
                    "see when you share or record your screen, and out of screenshots. You still see them. " +
                    "Turn off to take a screenshot that shows them.",
                systemImage: "eye.slash"
            )
        }
        .settingsItem(.hideFromScreenSharing)

        LabeledContent {
            Button(isChecking ? "Checking…" : "Check Now") { check() }
                .disabled(isChecking || !hidesPanels)
        } label: {
            Text(result ?? "Check that it works on this Mac: two small squares flash in a corner of the screen " +
                "while Cotabby takes a test capture. Needs the Screen Recording permission.")
        }
    }

    private func check() {
        isChecking = true
        Task { @MainActor in
            result = await ScreenShareVisibilityCheck.run().summary
            isChecking = false
        }
    }
}
