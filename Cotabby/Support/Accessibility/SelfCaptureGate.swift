import Foundation

/// File overview:
/// The pure decision behind Cotabby's "never complete inside our own UI" rule and its sanctioned
/// exceptions. It is kept free of Accessibility objects and timer state so the invariant that matters
/// most here can be unit-tested directly: completions must never leak into Cotabby's own settings
/// surfaces (search field, Extended Context editor, menus) except the boxes named for it: the
/// live-preview field, and the problem note's text, where the writer describes a problem and needs
/// the same help with spelling as anywhere else.
///
/// `FocusTracker` owns the AX reads; it hands the focused element's bundle and identifier to this type
/// and lets it answer yes/no.
enum SelfCaptureGate {
    /// Whether the focus pipeline may capture the currently focused element.
    ///
    /// Apps other than Cotabby are always allowed: this rule only constrains capturing Cotabby's own
    /// UI. When Cotabby itself is focused, capture is allowed only for a sanctioned element, matched
    /// by its own AX identifier or by its window's, and blocked for everything else.
    ///
    /// Why a window may be named: a SwiftUI `TextField` does not pass its `.accessibilityIdentifier`
    /// to the AppKit field Accessibility reports as focused (the note card's box read as empty on
    /// screen), while a window Cotabby makes itself takes one reliably. A window is named only when
    /// its one editable box is the sanctioned one, as the note card's is.
    ///
    /// Fails closed: with no sanctioned identifier configured, or identifiers that cannot be read,
    /// self-capture stays blocked. Both identifiers are `@autoclosure`s so the AX reads they wrap are
    /// skipped entirely for every other app (the common path, run on every poll tick), and the
    /// window's is read only when the element's own did not match.
    static func allowsCapture(
        focusedBundleIdentifier: String?,
        ignoredBundleIdentifier: String?,
        focusedElementIdentifier: @autoclosure () -> String?,
        focusedWindowIdentifier: @autoclosure () -> String? = nil,
        sanctionedElementIdentifiers: Set<String>
    ) -> Bool {
        // Not our own process: untouched by this rule.
        guard focusedBundleIdentifier == ignoredBundleIdentifier else { return true }
        // Our own process: allow only the sanctioned elements.
        guard !sanctionedElementIdentifiers.isEmpty else { return false }
        if let element = focusedElementIdentifier(), sanctionedElementIdentifiers.contains(element) { return true }
        guard let window = focusedWindowIdentifier() else { return false }
        return sanctionedElementIdentifiers.contains(window)
    }
}
