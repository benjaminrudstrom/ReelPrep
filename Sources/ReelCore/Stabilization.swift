import CoreGraphics
import Foundation

/// How the camera moved over a clip, frame by frame: where each frame's centre sits in the first frame's picture,
/// and how far the frame has rolled. Measured on the upright picture (the file's own rotation applied, before any
/// turn the user gives it), in pixels of a `width`×`height` copy, y up, angles in radians counter-clockwise.
public struct CameraPath: Codable, Sendable, Equatable {
    public var width: Double
    public var height: Double
    /// Each frame's time, seconds from the file's first frame.
    public var times: [Double]
    public var x: [Double]
    public var y: [Double]
    public var angle: [Double]

    public init(width: Double, height: Double, times: [Double] = [], x: [Double] = [], y: [Double] = [], angle: [Double] = []) {
        self.width = width
        self.height = height
        self.times = times
        self.x = x
        self.y = y
        self.angle = angle
    }

    public var count: Int { times.count }

    /// Adds the next frame, given how it maps onto the frame before it (a rotation by `turn` about the picture's
    /// centre, then a shift by `dx`, `dy`: Vision's registration of this frame onto the previous one).
    public mutating func append(time: Double, dx: Double, dy: Double, turn: Double) {
        guard let last = times.indices.last else {
            times = [time]; x = [width / 2]; y = [height / 2]; angle = [0]
            return
        }
        // The frame before maps into the first frame by R(angle) about its centre plus its position; this frame's
        // centre maps onto the frame before at centre + (dx, dy).
        let a = angle[last], c = cos(a), s = sin(a)
        times.append(time)
        x.append(x[last] + c * dx - s * dy)
        y.append(y[last] + s * dx + c * dy)
        angle.append(a + turn)
    }
}

/// The steadying of one clip: per analysed frame, how to move and turn the picture so the camera follows a smooth
/// path, and the zoom that keeps the frame covered. Offsets are fractions of the picture's width and height
/// (x right, y down), angles in radians counter-clockwise on screen.
public struct Steadying: Codable, Sendable, Equatable {
    public var times: [Double]
    public var dx: [Double]
    public var dy: [Double]
    public var angle: [Double]
    public var zoom: Double

    public init(times: [Double], dx: [Double], dy: [Double], angle: [Double], zoom: Double) {
        self.times = times
        self.dx = dx
        self.dy = dy
        self.angle = angle
        self.zoom = zoom
    }

    public static let none = Steadying(times: [], dx: [], dy: [], angle: [], zoom: 1)

    /// The correction at `t` (file seconds), between the analysed frames.
    public func at(_ t: Double) -> (dx: Double, dy: Double, angle: Double) {
        guard let first = times.first, let last = times.last else { return (0, 0, 0) }
        if t <= first { return (dx[0], dy[0], angle[0]) }
        if t >= last { return (dx[dx.count - 1], dy[dy.count - 1], angle[angle.count - 1]) }
        var lo = 0, hi = times.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        let f = (t - times[lo]) / max(times[hi] - times[lo], 1e-9)
        func mix(_ v: [Double]) -> Double { v[lo] + (v[hi] - v[lo]) * f }
        return (mix(dx), mix(dy), mix(angle))
    }

    /// The steadying of a `w`×`h` picture at `t`, in coordinates centred on the picture with y down (as on screen):
    /// turned and moved by the correction, then zoomed.
    public func centredTransform(w: Double, h: Double, at t: Double) -> CGAffineTransform {
        let c = at(t)
        return CGAffineTransform(rotationAngle: -c.angle)
            .concatenating(CGAffineTransform(translationX: c.dx * w, y: c.dy * h))
            .concatenating(CGAffineTransform(scaleX: zoom, y: zoom))
    }

    /// The same with y up (Core Image).
    public func centredTransformYUp(w: Double, h: Double, at t: Double) -> CGAffineTransform {
        let c = at(t)
        return CGAffineTransform(rotationAngle: c.angle)
            .concatenating(CGAffineTransform(translationX: c.dx * w, y: -c.dy * h))
            .concatenating(CGAffineTransform(scaleX: zoom, y: zoom))
    }
}

public enum Stabilizer {
    /// The most the steadying zooms in to keep the frame covered.
    public static let maxZoom = 1.12
    /// How smooth the camera path becomes: the width of the smoothing, in seconds.
    public static let smoothing = 1.0

    /// A smooth camera path for `path` and the corrections onto it. The smoothing is narrowed where a wide one would
    /// need more than `maxZoom`, so a big swing (a pan) is followed rather than fought.
    public static func steadying(_ path: CameraPath, smoothing: Double = Stabilizer.smoothing,
                                 maxZoom: Double = Stabilizer.maxZoom) -> Steadying {
        let n = path.count
        guard n > 2, let first = path.times.first, let last = path.times.last, last > first else { return .none }
        let fps = Double(n - 1) / (last - first)
        var best: Steadying?
        for sigma in [smoothing, smoothing * 0.6, smoothing * 0.35, smoothing * 0.2] {
            let s = corrections(path, sigmaFrames: sigma * fps)
            let z = zoomNeeded(s, w: path.width, h: path.height)
            var out = s
            out.zoom = z
            best = out
            if z <= maxZoom { break }
        }
        guard var result = best else { return .none }
        if result.zoom > maxZoom {
            // Even the narrowest smoothing wants more: scale the corrections down to what maxZoom covers.
            var k = 1.0
            while k > 0.05 {
                k *= 0.85
                var t = result
                t.dx = result.dx.map { $0 * k }
                t.dy = result.dy.map { $0 * k }
                t.angle = result.angle.map { $0 * k }
                if zoomNeeded(t, w: path.width, h: path.height) <= maxZoom { result = t; break }
            }
            result.zoom = min(maxZoom, zoomNeeded(result, w: path.width, h: path.height))
        }
        return result
    }

    /// The corrections onto the path smoothed with a Gaussian of `sigmaFrames` (zoom not set yet).
    static func corrections(_ p: CameraPath, sigmaFrames: Double) -> Steadying {
        let sx = smooth(p.x, sigmaFrames), sy = smooth(p.y, sigmaFrames), sa = smooth(p.angle, sigmaFrames)
        var dx: [Double] = [], dy: [Double] = [], da: [Double] = []
        for i in 0..<p.count {
            // Shown as if the camera were on the smooth path: frame i's picture turned by (angle - smooth angle)
            // about its centre, moved by R(-smooth angle)(position - smooth position). Pixels, y up.
            let a = sa[i], c = cos(-a), s = sin(-a)
            let ex = p.x[i] - sx[i], ey = p.y[i] - sy[i]
            let tx = c * ex - s * ey, ty = s * ex + c * ey
            dx.append(tx / p.width)
            dy.append(-ty / p.height)
            da.append(p.angle[i] - a)
        }
        return Steadying(times: p.times, dx: dx, dy: dy, angle: da, zoom: 1)
    }

    /// The least zoom (at least 1) at which every corrected frame still covers the whole picture.
    static func zoomNeeded(_ s: Steadying, w: Double, h: Double) -> Double {
        var zoom = 1.0
        let hw = w / 2, hh = h / 2
        for i in s.times.indices {
            // A corner q of the output maps back to R(-angle)(q / zoom - t) in the picture (y up here); it must stay
            // inside. Solved for the zoom per corner: |R(-a) q| / zoom - |shift| ≤ extent along each axis.
            let a = s.angle[i], c = cos(-a), sn = sin(-a)
            let tx = s.dx[i] * w, ty = -s.dy[i] * h
            let st = (c * tx - sn * ty, sn * tx + c * ty)
            for (qx, qy) in [(hw, hh), (-hw, hh), (hw, -hh), (-hw, -hh)] {
                let rx = c * qx - sn * qy, ry = sn * qx + c * qy
                // |rx / z - st.0| ≤ hw and |ry / z - st.1| ≤ hh.
                for (r, t, e) in [(rx, st.0, hw), (ry, st.1, hh)] where r != 0 {
                    let room = e - (r > 0 ? -t : t)
                    if room <= 0 { return .infinity }
                    zoom = max(zoom, abs(r) / room)
                }
            }
        }
        return zoom
    }

    /// A Gaussian moving average, the ends held (mirrored) so the path doesn't bend at the clip's ends.
    static func smooth(_ v: [Double], _ sigma: Double) -> [Double] {
        let n = v.count
        guard n > 1, sigma > 0.5 else { return v }
        let r = Int((3 * sigma).rounded(.up))
        let w = (-r...r).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        return (0..<n).map { i in
            var sum = 0.0, total = 0.0
            for k in -r...r {
                var j = i + k
                // Mirror around the ends: odd reflection keeps the slope at the end (no pull towards the middle).
                var value: Double
                if j < 0 { j = -j; value = 2 * v[0] - v[min(j, n - 1)] }
                else if j >= n { j = 2 * (n - 1) - j; value = 2 * v[n - 1] - v[max(j, 0)] }
                else { value = v[j] }
                sum += w[k + r] * value
                total += w[k + r]
            }
            return sum / total
        }
    }
}
