import Foundation
import FCPXMLKit

/// A clip filmed turned (a camera that writes portrait video as landscape, with no rotation in the file): quarter
/// turns clockwise, 0–3. The framing works on the turned clip (its width and height swapped for odd turns);
/// the export turns the file's own frames by the same amount.
public enum Turn {
    /// 0–3, whatever was given (-1 is 3).
    public static func normalized(_ q: Int) -> Int { ((q % 4) + 4) % 4 }

    /// A `w`×`h` clip's size after `turns` quarter turns.
    public static func size(w: Double, h: Double, turns: Int) -> (Double, Double) {
        normalized(turns) % 2 == 1 ? (h, w) : (w, h)
    }

    /// "90° right", "180°", "90° left".
    public static func label(_ q: Int) -> String {
        switch normalized(q) {
        case 1: return "90° right"
        case 2: return "180°"
        case 3: return "90° left"
        default: return "upright"
        }
    }
}

extension Reframe {
    /// Final Cut's transform for a clip whose file is `w`×`h`, turned `turns` quarter turns clockwise, with this
    /// framing of the turned clip. Final Cut (like the FCP7 writer and the render) fills the frame with the file's
    /// own size and then rotates, so the scale is corrected by the two fills' ratio and the turn is added to the tilt.
    public func fcpTransform(w: Double, h: Double, turns: Int, in shape: ReelShape) -> FCPTransform {
        let q = Turn.normalized(turns)
        let (tw, th) = Turn.size(w: w, h: h, turns: q)
        var t = fcpTransform(w: tw, h: th, in: shape)
        guard q != 0 else { return t }
        let W = Double(shape.width), H = Double(shape.height)
        let k = Reframe.fillScale(w: tw, h: th, frameW: W, frameH: H) / Reframe.fillScale(w: w, h: h, frameW: W, frameH: H)
        t.scale *= k
        t.scaleEnd = t.scaleEnd.map { $0 * k }
        // Counter-clockwise in Final Cut: a clockwise turn is negative. Kept within (-180, 180].
        var rotation = angle - 90 * Double(q)
        if rotation <= -180 { rotation += 360 }
        t.rotation = rotation
        return t
    }
}
