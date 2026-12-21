import AppKit
import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class ProblemNoteControllerTests: XCTestCase {
    private var panel: PanelSpy!
    private var saved: [ProblemNote] = []
    private var savedPictures: [Data?] = []
    private var picture = ProblemNotePictures.Taken.picture(Data([0x89, 0x50]))
    private var clipboard: Data?
    private var permissionAsks = 0
    private var seconds = 100.0
    private var moment = ProblemNote.Moment(before: "I wrote tihs", app: "com.example.chat")
    private var notes: ProblemNoteController!

    override func setUp() async throws {
        panel = PanelSpy()
        saved = []
        savedPictures = []
        notes = ProblemNoteController(
            panel: panel, version: "1.0", moment: { [unowned self] in moment },
            save: { [unowned self] note, picture in
                saved.append(note)
                savedPictures.append(picture)
            },
            pictures: .init(
                take: { [unowned self] in picture },
                askForPermission: { [unowned self] in permissionAsks += 1 },
                fromClipboard: { [unowned self] in clipboard }
            ),
            secondsNow: { [unowned self] in seconds }
        )
    }

    private func type(in app: String = "com.example.chat") {
        notes.noteKey(CapturedInputEvent(kind: .textMutation, keyCode: 0, characters: "a", flags: []), app: app)
    }

    func test_doubleClickAfterTyping_offersTheButton_andItOpensTheCardOnThatMoment() {
        // #given the writer just typed, and double-clicks the word that got no help
        type()
        notes.showHint(at: .zero, scene: .init(app: "com.example.chat"))
        XCTAssertNotNil(panel.openHint)

        // #when the text has changed by the time the button is clicked
        moment = .init(before: "something else")
        panel.openHint?()
        panel.model?.text = "no help here"
        panel.save?()

        // #then the note is about the moment of the double-click
        XCTAssertEqual(saved.first?.moment.before, "I wrote tihs")
        XCTAssertEqual(saved.first?.kind, .noWords)
        XCTAssertEqual(saved.first?.text, "no help here")
        XCTAssertNil(panel.openHint)
    }

    /// The writer asked to add the screen to a note, so it says what the text around the caret
    /// cannot (which window, what was on it).
    func test_pictureTakenAsTheCardOpens_isSavedWithTheNote() async {
        // #given a card opened from the shortcut, with a picture of the screen taken
        notes.open(near: .zero)
        await notes.pictureTask?.value
        XCTAssertNotNil(panel.model?.picture)
        XCTAssertEqual(panel.model?.addsPicture, true)

        // #when it is saved
        panel.model?.text = "no help here"
        panel.save?()

        // #then the picture goes with the note
        XCTAssertEqual(savedPictures, [Data([0x89, 0x50])])
    }

    func test_pictureUnticked_isNotSaved() async {
        // #given a card with a picture, which the writer unticks
        notes.open(near: .zero)
        await notes.pictureTask?.value
        panel.model?.addsPicture = false

        // #when it is saved
        panel.save?()

        // #then the note goes alone
        XCTAssertEqual(savedPictures, [nil])
    }

    func test_noPicture_whenNoneCouldBeTaken() async {
        // #given no picture to be had (no window to take)
        picture = .failed

        // #when the card opens and is saved
        notes.open(near: .zero)
        await notes.pictureTask?.value
        panel.save?()

        // #then there is nothing to tick and nothing saved
        XCTAssertNil(panel.model?.picture)
        XCTAssertEqual(savedPictures, [nil])
    }

    func test_severalKindsPicked_areAllSavedWithTheNote() {
        // #given a card where the writer picks two things that went wrong
        notes.open(near: .zero)
        panel.model?.toggle(.keys)
        panel.model?.toggle(.wrongWords)

        // #when it is saved
        panel.save?()

        // #then the note is about both, and about the one picked for them before as well
        XCTAssertEqual(saved.first?.allKinds, [.noWords, .wrongWords, .keys])
    }

    func test_everyKindUnpicked_savesTheNoteAsSomethingElse() {
        // #given a card whose picked kind the writer takes off again
        notes.open(near: .zero)
        panel.model?.toggle(.noWords)

        // #when it is saved
        panel.save?()

        // #then the note still has a kind, and the writer's words say what it is
        XCTAssertEqual(saved.first?.allKinds, [.other])
    }

    func test_noScreenRecording_theCardSaysSo_andItsButtonAsksForIt() async {
        // #given a Mac where Cotabby may not record the screen
        picture = .notAllowed

        // #when the card opens and the writer presses its button
        notes.open(near: .zero)
        await notes.pictureTask?.value
        XCTAssertEqual(panel.model?.pictureState, .notAllowed)
        panel.model?.allowScreenRecording()

        // #then macOS is asked, once
        XCTAssertEqual(permissionAsks, 1)
    }

    func test_screenshotPastedFromTheClipboard_isSavedWithTheNote() async {
        // #given a card with no picture of its own, and a screenshot the writer took on the clipboard
        picture = .notAllowed
        clipboard = Data([1, 2, 3])
        notes.open(near: .zero)
        await notes.pictureTask?.value

        // #when the writer pastes it and saves
        panel.model?.pastePicture()
        panel.save?()

        // #then that screenshot goes with the note
        XCTAssertEqual(panel.model?.pictureState, .taken)
        XCTAssertEqual(savedPictures, [Data([1, 2, 3])])
    }

    func test_pasteWithNoPictureOnTheClipboard_saysSo_andKeepsThePictureTaken() async {
        // #given a card with a picture taken, and only text on the clipboard
        notes.open(near: .zero)
        await notes.pictureTask?.value

        // #when the writer presses Paste
        panel.model?.pastePicture()

        // #then the card says there was nothing to paste, and the picture taken stays
        XCTAssertEqual(panel.model?.noPictureFrom, .clipboard)
        XCTAssertEqual(panel.model?.picture, Data([0x89, 0x50]))
    }

    func test_doubleClickInAnAppNotTypedIn_offersNothing() {
        type()
        notes.showHint(at: .zero, scene: .init(app: "com.example.files"))
        XCTAssertNil(panel.openHint)
    }

    func test_typingOn_takesTheButtonAway() {
        type()
        notes.showHint(at: .zero, scene: .init(app: "com.example.chat"))
        type()
        XCTAssertNil(panel.openHint)
    }

    func test_aThirdClick_meansTheParagraph_andOffersNothing() async throws {
        // #given three clicks in a row
        type()
        for count in 1...3 { notes.noteClick(count: count, at: .zero, scene: .init(app: "com.example.chat")) }

        // #when the wait for a third click is over
        try await Task.sleep(nanoseconds: 500_000_000)

        // #then nothing came up
        XCTAssertNil(panel.openHint)
    }

    func test_clickOnTheButtonItself_doesNotTakeItAwayBeforeItIsHeard() {
        type()
        notes.showHint(at: .zero, scene: .init(app: "com.example.chat"))
        panel.hintFrame = CGRect(x: 0, y: 0, width: 100, height: 30)
        notes.noteClick(count: 1, at: CGPoint(x: 10, y: 10), scene: .init())
        XCTAssertNotNil(panel.openHint)
    }

    func test_fromTheStripsMenu_theWordsThatWereUpAreInTheNote() {
        // #when opened from the menu, which has taken the strip down by now
        notes.open(near: .zero, shown: ["the", "there"])
        panel.save?()

        // #then they are still in the note, and "wrong words" was picked already
        XCTAssertEqual(saved.first?.moment.shown, ["the", "there"])
        XCTAssertEqual(saved.first?.kind, .wrongWords)
    }

    func test_shortcutPressedAgain_keepsWhatIsBeingWritten() {
        notes.open(near: .zero)
        panel.model?.text = "half a sen"
        notes.open(near: .zero)
        XCTAssertEqual(panel.model?.text, "half a sen")
        XCTAssertEqual(panel.cardsShown, 1)
    }

    func test_cancel_savesNothing() {
        notes.open(near: .zero)
        panel.model?.text = "never mind"
        panel.cancel?()
        XCTAssertTrue(saved.isEmpty)
        XCTAssertFalse(panel.isCardUp)
    }

    func test_savePressedTwice_savesOnce() {
        notes.open(near: .zero)
        panel.save?()
        panel.save?()
        XCTAssertEqual(saved.count, 1)
    }

    /// The real window, never key in the test host, so only its size is asked.
    func test_realCard_growsForTheDetails_andShrinksOnceSaved() {
        let real = ProblemNotePanelController(), model = ProblemNoteViewModel()
        model.start(with: moment)
        real.showCard(model, near: CGPoint(x: 400, y: 700), onSave: {}, onCancel: {})
        defer { real.hideCard() }
        func height(after change: () -> Void) -> CGFloat {
            change()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            return real.cardFrame?.height ?? 0
        }
        let closed = height {}
        let open = height { model.showsDetails = true }
        let saved = height { model.isSaved = true }
        XCTAssertGreaterThan(open, closed + 100)
        XCTAssertLessThan(saved, closed / 2)
    }

    func test_cardFrame_staysOnTheScreen() {
        // #given a caret in each corner of a small screen
        let screen = CGRect(x: 0, y: 0, width: 900, height: 600), size = CGSize(width: 400, height: 300)
        for point in [CGPoint(x: 2, y: 2), CGPoint(x: 899, y: 2), CGPoint(x: 2, y: 599), CGPoint(x: 899, y: 599), CGPoint(x: 450, y: 300)] {
            let frame = ProblemNotePanelController.frame(for: size, below: point, in: screen)
            XCTAssertTrue(screen.contains(frame), "\(point) put it at \(frame)")
        }
    }

    /// Draws the button and the three states of the card to pictures, for looking at.
    func test_pictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["COTABBY_NOTE_PICTURES"] else {
            throw XCTSkip("Set COTABBY_NOTE_PICTURES to a folder")
        }
        let model = ProblemNoteViewModel()
        model.start(with: .init(
            before: "{\"items\": [\n  {\"id\": 1, \"name\": \"first\"},\n  {\"id\": 2, \"name\": \"second\"}\n]}\n\n"
                + "So the second one is teh",
            after: "", textLength: 9_412, app: "com.example.chat", status: "The word strip was not drawn.",
            recent: .init(strips: 3, fixes: 1, slowestRead: 212)
        ))
        try draw(FeedbackHintView(onOpen: {}), to: "\(folder)/button.png")
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/card.png")
        model.toggle(.keys)
        model.show(.notAllowed)
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/not-allowed.png")
        model.usePicture(nil, from: .clipboard)
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/nothing-to-paste.png")
        let sample = NSImage(size: CGSize(width: 700, height: 420), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let bitmap = try XCTUnwrap(sample.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        model.show(.picture(png))
        model.noPictureFrom = nil
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/taken.png")
        model.picture = nil
        model.show(.failed)
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/failed.png")
        model.showsDetails = true
        model.text = "Nothing came up after I pasted the JSON, and I had typed two full sentences under it by then"
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/details.png")
        model.showsDetails = false
        model.isDropTargeted = true
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/dragging-over.png")
        model.isDropTargeted = false
        model.usePicture(nil, from: .drop)
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/not-a-picture.png")
        model.isSaved = true
        try draw(ProblemNoteView(model: model, onSave: {}, onCancel: {}), to: "\(folder)/saved.png")
    }

    private func draw(_ view: some View, to path: String) throws {
        let hosting = NSHostingView(rootView: view.padding(20).background(Color(white: 0.35)).environment(\.colorScheme, .dark))
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: picture)
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}

@MainActor
private final class PanelSpy: ProblemNotePresenting {
    private(set) var isCardUp = false
    private(set) var cardsShown = 0
    private(set) var openHint: (() -> Void)?
    private(set) var model: ProblemNoteViewModel?
    private(set) var save: (() -> Void)?
    private(set) var cancel: (() -> Void)?
    var hintFrame = CGRect.null

    func showHint(near point: CGPoint, onOpen: @escaping () -> Void) { openHint = onOpen }
    func hideHint() { openHint = nil }
    func isOnHint(_ point: CGPoint) -> Bool { hintFrame.contains(point) }
    func showCard(
        _ model: ProblemNoteViewModel, near point: CGPoint, onSave: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        (self.model, save, cancel) = (model, onSave, onCancel)
        isCardUp = true
        cardsShown += 1
    }
    func hideCard() { isCardUp = false }
}

// MARK: - Dropping a screenshot on the card

/// The writer reported that a screenshot dragged onto the card did nothing: the card had no place
/// that took a drop. These go through the drop the way AppKit delivers one, with a real pasteboard.
extension ProblemNoteControllerTests {
    func test_screenshotFileDroppedOnTheCard_isSavedWithTheNote() async throws {
        // #given a card with no picture of its own, and a screenshot file dragged over it
        picture = .notAllowed
        notes.open(near: .zero)
        await notes.pictureTask?.value
        let model = try XCTUnwrap(panel.model)
        let drop = NoteCardDropView(model: model, content: NSView())
        let drag = try FakeDrag(pasteboard: pasteboard(with: [screenshotFile(width: 300, height: 200) as NSURL]))

        // #when it is dropped and the note saved
        XCTAssertEqual(drop.draggingEntered(drag), .copy)
        XCTAssertTrue(drop.performDragOperation(drag))
        panel.save?()

        // #then the screenshot goes with the note
        XCTAssertEqual(model.pictureState, .taken)
        let saved = try XCTUnwrap(savedPictures.first.flatMap { $0 })
        XCTAssertEqual(NSBitmapImageRep(data: saved)?.pixelsWide, 300)
    }

    func test_pictureDraggedOutOfAnApp_asImageData_isSavedWithTheNote() async throws {
        // #given a card up, and a picture dragged out of an app as image data, with no file
        notes.open(near: .zero)
        await notes.pictureTask?.value
        let model = try XCTUnwrap(panel.model)
        let drop = NoteCardDropView(model: model, content: NSView())
        let board = pasteboard(with: [])
        board.setData(try XCTUnwrap(bitmap(width: 120, height: 80).tiffRepresentation), forType: .tiff)

        // #when it is dropped and the note saved
        XCTAssertTrue(drop.performDragOperation(FakeDrag(pasteboard: board)))
        panel.save?()

        // #then that picture replaces the one taken as the card opened
        let saved = try XCTUnwrap(savedPictures.first.flatMap { $0 })
        XCTAssertEqual(NSBitmapImageRep(data: saved)?.pixelsWide, 120)
    }

    func test_fileThatIsNotAPicture_isRefused_andThePictureTakenStays() async throws {
        // #given a card with a picture taken, and a text file dragged over it
        notes.open(near: .zero)
        await notes.pictureTask?.value
        let model = try XCTUnwrap(panel.model)
        let drop = NoteCardDropView(model: model, content: NSView())
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID().uuidString).txt")
        try Data("not a picture".utf8).write(to: text)
        let drag = FakeDrag(pasteboard: pasteboard(with: [text as NSURL]))

        // #when it comes over the card and is let go
        let offered = drop.draggingEntered(drag)
        let taken = drop.performDragOperation(drag)

        // #then the card does not light up for it, says so, and keeps its picture
        XCTAssertEqual(offered, [])
        XCTAssertFalse(model.isDropTargeted)
        XCTAssertFalse(taken)
        XCTAssertEqual(model.noPictureFrom, .drop)
        XCTAssertEqual(model.picture, Data([0x89, 0x50]))
    }

    func test_screenshotDraggedOverTheCard_lightsTheDropBox_untilItLeaves() throws {
        // #given a card and a screenshot being dragged
        let model = ProblemNoteViewModel()
        let drop = NoteCardDropView(model: model, content: NSView())
        let drag = try FakeDrag(pasteboard: pasteboard(with: [screenshotFile(width: 40, height: 40) as NSURL]))

        // #when it comes over the card, then leaves
        _ = drop.draggingEntered(drag)
        let litWhileOver = model.isDropTargeted
        drop.draggingExited(drag)

        // #then the box was lit only while it was over the card
        XCTAssertTrue(litWhileOver)
        XCTAssertFalse(model.isDropTargeted)
    }

    func test_bigScreenshot_isMadeSmallerBeforeItGoesWithTheNote() throws {
        // #given a screenshot of a large screen at full resolution
        let board = try pasteboard(with: [screenshotFile(width: 5_000, height: 2_500) as NSURL])

        // #when it is read for a note
        let png = try XCTUnwrap(NotePictureReader.png(from: board))

        // #then its longest side is cut down to what a note needs, in proportion
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(bitmap.pixelsWide, Int(NotePictureReader.longestSide))
        XCTAssertEqual(bitmap.pixelsHigh, Int(NotePictureReader.longestSide) / 2)
    }

    func test_noteCard_takesADropAnywhereOnIt() throws {
        // #given the card's content as the panel builds it
        let content = ProblemNotePanelController.cardContent(for: ProblemNoteViewModel(), onSave: {}, onCancel: {})
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 500, height: 600), styleMask: .borderless, backing: .buffered, defer: false
        )
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // #then the whole card takes dragged screenshots, and nothing drawn inside it takes them
        // first: AppKit gives a drag to the innermost view under the pointer that registered for it
        let drop = try XCTUnwrap(content as? NoteCardDropView)
        XCTAssertTrue(drop.registeredDraggedTypes.contains(.fileURL))
        XCTAssertTrue(drop.registeredDraggedTypes.contains(.tiff))
        XCTAssertEqual(descendants(of: drop).filter { !$0.registeredDraggedTypes.isEmpty }.map { "\(Swift.type(of: $0))" }, [])
        XCTAssertGreaterThan(content.fittingSize.height, 100)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func pasteboard(with objects: [NSPasteboardWriting]) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("cotabby-tests-\(UUID().uuidString)"))
        board.clearContents()
        if !objects.isEmpty { board.writeObjects(objects) }
        addTeardownBlock { board.releaseGlobally() }
        return board
    }

    private func bitmap(width: Int, height: Int) throws -> NSBitmapImageRep {
        try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
    }

    /// A PNG file of exactly this many pixels, like the one a screenshot leaves on the desktop.
    private func screenshotFile(width: Int, height: Int) throws -> URL {
        let bitmap = try bitmap(width: width, height: height)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Screenshot-\(UUID().uuidString).png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

/// A drag as AppKit hands it to a view, holding a real pasteboard.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
