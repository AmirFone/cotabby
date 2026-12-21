import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The panels behind the problem note, as `ProblemNoteController` needs them. A protocol so the
/// controller's rules can be tested without putting windows on the screen.
@MainActor
protocol ProblemNotePresenting: AnyObject {
    var isCardUp: Bool { get }
    /// Whether keys typed now go to the card: it is up and still the window that has the keyboard.
    /// A click back into the text takes the keyboard away and leaves the card on screen.
    var cardHasKeys: Bool { get }
    /// Gives the card the keyboard again, with what was typed in it still there.
    func focusCard()
    func showHint(near point: CGPoint, onOpen: @escaping () -> Void)
    func hideHint()
    /// Whether a click at this place is on the button itself.
    func isOnHint(_ point: CGPoint) -> Bool
    func showCard(_ model: ProblemNoteViewModel, near point: CGPoint, onSave: @escaping () -> Void, onCancel: @escaping () -> Void)
    func hideCard()
}

extension ProblemNotePresenting {
    var cardHasKeys: Bool { isCardUp }
    /// The card as it goes in its panel: the whole card takes a dropped screenshot, not one small
    /// spot of it, so a picture let go anywhere on it is never lost.
    static func cardContent(
        for model: ProblemNoteViewModel, onSave: @escaping () -> Void, onCancel: @escaping () -> Void
    ) -> NSView {
        let card = FirstClickHostingView(rootView: AnyView(ProblemNoteView(model: model, onSave: onSave, onCancel: onCancel)))
        return NoteCardDropView(model: model, content: card)
    }

    func focusCard() {}
}

/// File overview:
/// Owns the two windows of the problem note: the small button and the card.
///
/// The button is like Cotabby's other panels: it can never take the keyboard, so the writer's next
/// key still goes to their text. The card has to take it, since a note is typed. It is a
/// *non-activating* panel that can become key: macOS gives it the keys while the app underneath stays
/// the active app, so when the card closes the writer is back in their text box with no click.
@MainActor
final class ProblemNotePanelController: ProblemNotePresenting {
    private static let gap: CGFloat = 12
    private var hint: NotePanel?
    private var card: NotePanel?
    /// Where the card hangs from, kept so that a taller card grows downwards from the same place.
    private var cardAnchor = CGPoint.zero
    private var cardChanges: AnyCancellable?

    var isCardUp: Bool { card != nil }
    var cardHasKeys: Bool { card.map { !$0.lostKeys } ?? false }
    var cardFrame: CGRect? { card?.frame }

    func showHint(near point: CGPoint, onOpen: @escaping () -> Void) {
        hideHint()
        let panel = NotePanel(takesKeys: false)
        panel.contentView = FirstClickHostingView(rootView: AnyView(FeedbackHintView(onOpen: onOpen)))
        place(panel, below: point)
        panel.orderFrontRegardless()
        hint = panel
    }

    func hideHint() {
        hint?.orderOut(nil)
        hint = nil
    }

    func isOnHint(_ point: CGPoint) -> Bool { hint?.frame.contains(point) ?? false }

    func showCard(
        _ model: ProblemNoteViewModel, near point: CGPoint, onSave: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        hideCard()
        let panel = NotePanel(takesKeys: true)
        // How the focus tracker knows the card's box from Cotabby's other windows, where it never helps.
        panel.setAccessibilityIdentifier(ProblemNote.cardAccessibilityIdentifier)
        panel.contentView = Self.cardContent(for: model, onSave: onSave, onCancel: onCancel)
        cardAnchor = point
        place(panel, below: point)
        panel.makeKeyAndOrderFront(nil)
        card = panel
        // The card grows with the text, the details, and shrinks to one line once saved. Received on
        // the next turn of the run loop: the model says so before it changes, and SwiftUI lays the
        // card out after.
        cardChanges = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.fitCard() }
        }
    }

    func focusCard() {
        card?.makeKeyAndOrderFront(nil)
    }

    func hideCard() {
        cardChanges = nil
        card?.orderOut(nil)
        card = nil
    }

    private func fitCard() {
        guard let card else { return }
        place(card, below: cardAnchor)
    }

    /// Below the point, or above it where the screen ends, and always whole on that screen.
    private func place(_ panel: NSPanel, below point: CGPoint) {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        panel.setFrame(Self.frame(for: content.fittingSize, below: point, in: visible), display: true)
    }

    nonisolated static func frame(for size: CGSize, below point: CGPoint, in visible: CGRect) -> CGRect {
        let below = point.y - gap - size.height
        let top = below >= visible.minY ? below : min(point.y + gap, visible.maxY - size.height)
        let left = min(max(point.x - size.width / 3, visible.minX + gap), visible.maxX - size.width - gap)
        return CGRect(x: left, y: max(top, visible.minY), width: size.width, height: size.height).integral
    }
}

/// Answers the first click: in a window that is not key, AppKit otherwise spends it on making the
/// window key. Not generic, for the compiler's sake (see `CandidateListHostingView`).
private final class FirstClickHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class NotePanel: NSPanel {
    private let takesKeys: Bool
    /// Set when the keyboard went to another window while the card stayed up. Not `isKeyWindow`:
    /// that is also false for a moment before the card first takes the keys.
    private(set) var lostKeys = false

    init(takesKeys: Bool) {
        self.takesKeys = takesKeys
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 240), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        ScreenSharePrivacy.shared.protect(self)
    }

    override var canBecomeKey: Bool { takesKeys }

    override func becomeKey() {
        lostKeys = false
        super.becomeKey()
    }

    override func resignKey() {
        lostKeys = takesKeys
        super.resignKey()
    }
    override var canBecomeMain: Bool { false }
}

/// Holds the card and takes a screenshot dropped anywhere on it. An AppKit view and not SwiftUI's
/// `onDrop`: it reads the drag's pasteboard with the same `NotePictureReader` that Paste uses, so
/// a screenshot file, a picture dragged out of an app, and one copied are all read one way, and
/// the drop can be tested with a real pasteboard.
///
/// The card's SwiftUI content registers for no dragged types, so AppKit walks up from whatever is
/// under the pointer to this view. Only the text box, while typing in it, takes drops of its own.
final class NoteCardDropView: NSView {
    private let model: ProblemNoteViewModel

    init(model: ProblemNoteViewModel, content: NSView) {
        self.model = model
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        // Pinned on every side, so the panel sizes itself to the card (`fittingSize`) as before.
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        registerForDraggedTypes(NotePictureReader.draggedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let mayBeAPicture = NotePictureReader.mayHoldAPicture(sender.draggingPasteboard)
        model.isDropTargeted = mayBeAPicture
        return mayBeAPicture ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        model.isDropTargeted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        model.isDropTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        model.isDropTargeted = false
        let board = sender.draggingPasteboard
        if let png = NotePictureReader.png(from: board) {
            model.usePicture(png, from: .drop)
            return true
        }
        // A picture from an app that writes its file only once dropped (Photos, some browsers).
        if let promise = (board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver])?.first {
            receive(promise)
            return true
        }
        model.usePicture(nil, from: .drop)
        return false
    }

    private func receive(_ promise: NSFilePromiseReceiver) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cotabby-dropped-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            model.usePicture(nil, from: .drop)
            return
        }
        promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { [weak model] url, error in
            let png = error == nil ? NotePictureReader.png(fromFileAt: url) : nil
            try? FileManager.default.removeItem(at: folder)
            MainActor.assumeIsolated { model?.usePicture(png, from: .drop) }
        }
    }
}

/// Reads a picture for a note off a pasteboard (the clipboard, or a drag's) as PNG, and makes a
/// large one smaller: a full-resolution screenshot of a big screen is tens of megabytes as PNG,
/// and every note's picture goes into the export as base64.
enum NotePictureReader {
    /// Long enough to read the text of a whole window on a large screen.
    static let longestSide: CGFloat = 2_400

    static var draggedTypes: [NSPasteboard.PasteboardType] {
        let promised: [NSPasteboard.PasteboardType] = NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }
        return [.fileURL, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)] + promised
    }

    private static let pictureFilesOnly: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]
    ]

    /// Whether a drag looks like a picture, before it is let go: a picture file, picture data, or
    /// a promise of a picture file. Anything else is refused, so the box does not light up for it.
    static func mayHoldAPicture(_ board: NSPasteboard) -> Bool {
        if board.canReadObject(forClasses: [NSURL.self], options: pictureFilesOnly) { return true }
        if board.availableType(from: [.png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]) != nil { return true }
        let promised = (board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []
        return promised.contains { $0.fileTypes.contains { UTType($0)?.conforms(to: .image) == true } }
    }

    /// The first picture on the pasteboard as PNG: a picture file first (a screenshot dragged
    /// from its thumbnail or from Finder), then picture data (copied, or dragged out of an app).
    static func png(from board: NSPasteboard) -> Data? {
        if let url = (board.readObjects(forClasses: [NSURL.self], options: pictureFilesOnly) as? [URL])?.first {
            return png(fromFileAt: url)
        }
        guard board.availableType(from: [.png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]) != nil,
              let image = NSImage(pasteboard: board) else { return nil }
        return png(from: image)
    }

    static func png(fromFileAt url: URL) -> Data? {
        NSImage(contentsOf: url).flatMap(png(from:))
    }

    /// The image as PNG at its own pixel size, or with its longest side cut to `longestSide`.
    static func png(from image: NSImage) -> Data? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let longest = CGFloat(max(source.width, source.height))
        guard longest > longestSide else { return NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:]) }
        let scale = longestSide / longest
        let width = Int((CGFloat(source.width) * scale).rounded()), height = Int((CGFloat(source.height) * scale).rounded())
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}
