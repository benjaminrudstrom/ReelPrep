import CoreGraphics
import SwiftUI
import Testing
@testable import ReelUI

/// The thumbnails of a turned clip are turned the same way (clockwise for a turn to the right).
@MainActor @Suite struct ThumbTurnTests {
    /// A 2×1 still: red on the left, blue on the right.
    func still() -> CGImage {
        let ctx = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1); ctx.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        return ctx.makeImage()!
    }

    /// Whether the top of the rendered thumb is red (rather than blue).
    func topIsRed(turns: Int) throws -> Bool {
        let r = ImageRenderer(content: Thumb(image: still(), turns: turns).frame(width: 10, height: 20))
        let img = try #require(r.cgImage)
        let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let p = ctx.data!.bindMemory(to: UInt8.self, capacity: img.width * img.height * 4)
        // Row 0 of the bitmap context's memory is the image's top row; sample its middle.
        let i = (img.width / 2) * 4
        return p[i] > p[i + 2]
    }

    @Test func turnedRightPutsTheLeftOnTop() throws {
        #expect(try topIsRed(turns: 1))    // clockwise: the left side goes to the top
        #expect(try !topIsRed(turns: 3))   // counter-clockwise: the right side goes to the top
    }
}
