import AppKit
import CoreGraphics
import ScreenCaptureKit

/// File overview:
/// Finds out, on this Mac, whether a window marked as hidden from screen sharing really is left
/// out of a capture (`ScreenSharePrivacy`).
///
/// Why this exists: the flag that hides a window is honoured by the window server, and whether
/// it is honoured for the capture path meeting apps use has changed between macOS versions.
/// Reading about it settles nothing for the Mac in front of the writer. A test does: put up two
/// small squares for a moment, one hidden and one ordinary, take the same kind of capture a
/// meeting app takes (ScreenCaptureKit), and look for each colour in the picture. The ordinary
/// square proves the capture works; the hidden one must not be in it.
///
/// It needs the Screen Recording permission, because it captures the screen. Without it the
/// answer is "cannot tell", never a guess. The picture is a strip of screen a few dozen points
/// wide around the two squares; it is counted and dropped, never stored or sent.
@MainActor
enum ScreenShareVisibilityCheck {
    enum Outcome: Equatable {
        /// The hidden square was not in the capture and the ordinary one was.
        case hidden
        /// Both squares were in the capture: this macOS does not honour the flag for this path.
        case visible
        case cannotTell(String)

        var summary: String {
            switch self {
            case .hidden:
                return "Hidden. A capture of this screen showed an ordinary window and not Cotabby's."
            case .visible:
                return "Not hidden on this version of macOS: a capture of this screen showed Cotabby's window too."
            case .cannotTell(let reason):
                return "Could not check: \(reason)"
            }
        }
    }

    /// The pixels found of each test square.
    struct Found: Equatable {
        var hiddenSquare = 0
        var ordinarySquare = 0
    }

    private static let side: CGFloat = 36
    private static let gap: CGFloat = 24
    /// A square is "in the picture" when this share of its area shows its colour. Low, so a
    /// square half covered by something else still counts; far above stray pixels of the colour.
    private static let shareThatCounts = 0.2

    static func run() async -> Outcome {
        guard CGPreflightScreenCaptureAccess() else {
            return .cannotTell("Cotabby needs the Screen Recording permission to take the test capture.")
        }
        guard let screen = NSScreen.main,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return .cannotTell("no display was found.") }

        let origin = CGPoint(x: screen.visibleFrame.minX + gap, y: screen.visibleFrame.minY + gap)
        let hiddenFrame = CGRect(x: origin.x, y: origin.y, width: side, height: side)
        let ordinaryFrame = hiddenFrame.offsetBy(dx: side + gap, dy: 0)
        let hiddenSquare = square(frame: hiddenFrame, color: .magenta, sharingType: ScreenSharePrivacy.sharingType(hidden: true))
        let ordinarySquare = square(frame: ordinaryFrame, color: .green, sharingType: ScreenSharePrivacy.sharingType(hidden: false))
        hiddenSquare.orderFrontRegardless()
        ordinarySquare.orderFrontRegardless()
        defer {
            hiddenSquare.close()
            ordinarySquare.close()
        }
        // The window server needs a few frames to have both squares in what it composes.
        try? await Task.sleep(nanoseconds: 300_000_000)

        let area = hiddenFrame.union(ordinaryFrame).insetBy(dx: -gap / 2, dy: -gap / 2)
        do {
            let image = try await capture(area, of: screen, displayID: displayID)
            let scale = Double(image.width) / Double(area.width)
            return outcome(found: count(in: image), pixelsPerSquare: Int(Double(side * side) * scale * scale))
        } catch {
            return .cannotTell(error.localizedDescription)
        }
    }

    /// What the counts say. Pure, so the rule is tested without a screen.
    nonisolated static func outcome(found: Found, pixelsPerSquare: Int) -> Outcome {
        let needed = Int(Double(pixelsPerSquare) * shareThatCounts)
        guard needed > 0, found.ordinarySquare >= needed else {
            return .cannotTell("the test capture did not show an ordinary window either, so it proves nothing.")
        }
        return found.hiddenSquare >= needed ? .visible : .hidden
    }

    /// Counts the pixels that are clearly one of the two test colours. The bounds are wide: a
    /// capture passes through the display's colour profile, which shifts pure colours a little.
    nonisolated static func count(in image: CGImage) -> Found {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return Found() }
        var found = Found()
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let (red, green, blue) = (pixels[index], pixels[index + 1], pixels[index + 2])
            if red > 190, blue > 190, green < 110 {
                found.hiddenSquare += 1
            } else if green > 190, red < 130, blue < 130 {
                found.ordinarySquare += 1
            }
        }
        return found
    }

    private static func square(frame: CGRect, color: NSColor, sharingType: NSWindow.SharingType) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = color
        panel.isOpaque = true
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        // The level of Cotabby's own panels, so the test is of a window like them.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.sharingType = sharingType
        return panel
    }

    private static func capture(_ area: CGRect, of screen: NSScreen, displayID: CGDirectDisplayID) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw WindowScreenshotError.captureFailed("the display is not available for capture.")
        }
        // Nothing is excluded by hand: the capture is what a meeting app sharing this whole
        // display gets, and the flag alone has to keep the hidden square out of it.
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        // AppKit measures from the bottom left of the screen, the capture from its top left.
        configuration.sourceRect = CGRect(
            x: area.minX - screen.frame.minX, y: screen.frame.maxY - area.maxY, width: area.width, height: area.height
        )
        configuration.width = Int(area.width * screen.backingScaleFactor)
        configuration.height = Int(area.height * screen.backingScaleFactor)
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}
