import AppKit
import Carbon.HIToolbox
import Logging

/// File overview:
/// Builds the problem note (`ProblemNoteController`) and connects its four ways in. Kept out of the
/// environment's initializer, which is a long list of such connections already.
extension CotabbyAppEnvironment {
    /// The app the writer is in. Asked of macOS and not read off the focus snapshot: the notes
    /// matter most in an app Cotabby cannot read, and there the snapshot may name the one before it.
    static func appInFront() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    static func makeProblemNotes(
        focusModel: FocusTrackingModel, trainingLog: TrainingLog, strip: WordPredictionController,
        panels: [CandidateListPanelController], disabledReason: @escaping (FocusSnapshot) -> String?
    ) -> ProblemNoteController {
        ProblemNoteController(
            panel: ProblemNotePanelController(),
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            moment: { [weak focusModel, weak strip] in
                let snapshot = focusModel?.snapshot ?? .inactive
                return ProblemNote.Moment(
                    snapshot: snapshot,
                    // From the menu bar Cotabby itself is in front; the note is about the app before it.
                    app: appInFront() == Bundle.main.bundleIdentifier
                        ? focusModel?.latestExternalApplication?.bundleIdentifier : appInFront(),
                    shown: panels.flatMap(\.wordsOnScreen),
                    reason: disabledReason(snapshot) ?? strip?.lastHideReason,
                    recent: trainingLog.recentSummary
                )
            },
            save: { note, picture in if !trainingLog.noteProblem(note, picture: picture) { throw ProblemNoteNotSaved() } },
            pictures: .init(
                take: { [weak focusModel] in
                    // The field the writer was in, read now: once the card is up, the focus is the card.
                    guard CGPreflightScreenCaptureAccess() else { return .notAllowed }
                    guard let context = focusModel?.snapshot.context, !context.isSecure,
                          context.bundleIdentifier != Bundle.main.bundleIdentifier else { return .failed }
                    return await pictureOfTheScreen(around: context).map { .picture($0) } ?? .failed
                },
                askForPermission: askForScreenRecording,
                fromClipboard: pictureOnTheClipboard
            )
        )
    }

    /// The window around the field, as a PNG, the size the review of a note needs: enough lines
    /// above the caret to see what was being written, and small enough to keep many of. Nil when
    /// there was no window to take. ScreenCaptureKit takes the app's own window alone, so none of
    /// Cotabby's panels is in it.
    private static func pictureOfTheScreen(around context: FocusedInputSnapshot) async -> Data? {
        do {
            let shot = try await WindowScreenshotService().captureSnapshot(around: context, snapshotDimension: 1_400)
            return NSBitmapImageRep(cgImage: shot.image).representation(using: .png, properties: [:])
        } catch {
            CotabbyLogger.app.debug("Note picture: the window could not be taken")
            return nil
        }
    }

    /// macOS shows its own Screen Recording question only the first time an app asks. After
    /// that the answer can only be changed in System Settings, so the pane is opened for the
    /// writer, where Cotabby is in the list to switch on.
    private static func askForScreenRecording() {
        guard !CGRequestScreenCaptureAccess(),
              let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        NSWorkspace.shared.open(pane)
    }

    /// The first picture on the clipboard, as PNG: a screenshot taken with Control+Shift+Command+4
    /// goes there, and so does an image copied from Preview or a browser.
    private static func pictureOnTheClipboard() -> Data? {
        guard let image = NSImage(pasteboard: .general), let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    static func listen(
        for notes: ProblemNoteController, inputMonitor: InputMonitor, focusModel: FocusTrackingModel,
        panels: [CandidateListPanelController], trainingLog: TrainingLog
    ) {
        for panel in panels {
            panel.onFeedback = { [weak notes] shown in notes?.open(near: NSEvent.mouseLocation, shown: shown) }
        }
        inputMonitor.onClickCount = { [weak notes, weak focusModel] count in
            notes?.noteClick(count: count, at: NSEvent.mouseLocation, scene: .init(
                app: appInFront(), isPanelUp: panels.contains { !$0.wordsOnScreen.isEmpty },
                isSecureField: focusModel?.snapshot.context?.isSecure ?? false
            ))
        }
        // What is typed in the card is not the writer's text, so none of it goes into the training
        // record. It is still typed by the same writer, slips and all, and the strip and the fixes
        // work there as in any field: the card's box is one of the two of Cotabby's own that the
        // focus tracker reads (`ProblemNote.cardAccessibilityIdentifier`). They used to stand down
        // for the whole card, and the note asking for help was the one place without it.
        trainingLog.standsDown = { [weak notes, weak focusModel] in
            notes?.cardHasKeys == true || focusModel?.snapshot.bundleIdentifier == Bundle.main.bundleIdentifier
        }
        guard !AppDelegate.isRunningUnderXCTest else { return }
        notes.shortcut = GlobalHotKey(keyCode: kVK_ANSI_F, modifiers: controlKey | optionKey) { [weak notes, weak focusModel] in
            let caret = focusModel?.snapshot.context?.caretRect
            notes?.open(near: caret.map { CGPoint(x: $0.minX, y: $0.minY) } ?? NSEvent.mouseLocation)
        }
        if notes.shortcut == nil { CotabbyLogger.app.warning("Could not register the feedback shortcut") }
    }
}

extension ProblemNote.Moment {
    /// Nothing is taken from a password field but the fact that it was one.
    init(snapshot: FocusSnapshot, app: String?, shown: [String], reason: String?, recent: RecentActivity.Summary) {
        let context = snapshot.context.flatMap { $0.isSecure ? nil : $0 }
        let status: String
        if case .supported = snapshot.capability { status = reason ?? "" } else { status = snapshot.capability.summary }
        self.init(
            before: context.map { String($0.precedingText.suffix(ProblemNote.mostBefore)) },
            after: context.map { String($0.trailingText.prefix(ProblemNote.mostAfter)) },
            textLength: context?.precedingText.count, app: app, field: context?.role,
            status: status, shown: shown, recent: recent
        )
    }
}
