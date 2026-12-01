import CoreGraphics
import XCTest
@testable import Cotabby

/// The check that says whether hiding from screen sharing works on this Mac takes a capture and
/// counts two colours in it. These lock down the counting and the verdict; the capture itself
/// needs a screen and a permission and is run on the installed app.
final class ScreenShareVisibilityCheckTests: XCTestCase {
    /// A picture of `width` x 10 pixels, grey, with a block of each given colour.
    private func picture(magentaColumns: Int, greenColumns: Int, width: Int = 60) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: 10, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 10))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: magentaColumns, height: 10))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: width - greenColumns, y: 0, width: greenColumns, height: 10))
        return try XCTUnwrap(context.makeImage())
    }

    func test_count_findsEachSquaresPixelsAndNothingInPlainScreen() throws {
        let found = ScreenShareVisibilityCheck.count(in: try picture(magentaColumns: 12, greenColumns: 20))

        XCTAssertEqual(found, .init(hiddenSquare: 120, ordinarySquare: 200))
    }

    func test_onlyTheOrdinarySquareInTheCapture_meansHidden() {
        let outcome = ScreenShareVisibilityCheck.outcome(found: .init(hiddenSquare: 3, ordinarySquare: 5_000), pixelsPerSquare: 5_184)

        XCTAssertEqual(outcome, .hidden)
    }

    func test_bothSquaresInTheCapture_meansNotHidden() {
        let outcome = ScreenShareVisibilityCheck.outcome(found: .init(hiddenSquare: 5_100, ordinarySquare: 5_000), pixelsPerSquare: 5_184)

        XCTAssertEqual(outcome, .visible)
    }

    func test_captureWithoutTheOrdinarySquare_provesNothing() {
        // #given a capture that shows neither square (a blank picture, or the squares were covered)
        let outcome = ScreenShareVisibilityCheck.outcome(found: .init(hiddenSquare: 0, ordinarySquare: 12), pixelsPerSquare: 5_184)

        // #then it is not reported as hidden
        guard case .cannotTell = outcome else { return XCTFail("expected no verdict, got \(outcome)") }
    }
}
