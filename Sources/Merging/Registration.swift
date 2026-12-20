import Accelerate
import Foundation

/// A small brightness image for finding out how photos have moved against each other.
public struct GrayImage: Sendable {
    public let width: Int, height: Int
    public var pixels: [Float]

    public init(width: Int, height: Int, pixels: [Float]) {
        precondition(pixels.count == width * height, "Buffer size does not match image size")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    func half() -> GrayImage {
        let w = width / 2, h = height / 2
        var result = [Float](repeating: 0, count: w * h)
        pixels.withUnsafeBufferPointer { source in
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * 2 * width + x * 2
                    result[y * w + x] = (source[i] + source[i + 1] + source[i + width] + source[i + width + 1]) / 4
                }
            }
        }
        return GrayImage(width: w, height: h, pixels: result)
    }

    /// Detail relative to its surroundings. Exposure, vignetting and most of the blur drop out. Clipped places are not a number.
    func normalized(radius: Int) -> GrayImage {
        let count = vDSP_Length(width * height)
        var squares = [Float](repeating: 0, count: pixels.count)
        vDSP_vsq(pixels, 1, &squares, 1, count)
        let mean = Self.box(pixels, width, height, radius), power = Self.box(squares, width, height, radius)
        var result = [Float](repeating: 0, count: pixels.count)
        for i in result.indices { result[i] = pixels[i] > 0.97 ? .nan : (pixels[i] - mean[i]) / (max(0, power[i] - mean[i] * mean[i]).squareRoot() + 0.02) }
        return GrayImage(width: width, height: height, pixels: result)
    }

    /// Average over a square, with running sums, so the radius does not matter for the speed. Edges are repeated.
    static func box(_ source: [Float], _ width: Int, _ height: Int, _ radius: Int) -> [Float] {
        let share = 1 / Float(2 * radius + 1)
        var rows = [Float](repeating: 0, count: source.count), result = rows
        source.withUnsafeBufferPointer { from in
            for y in 0..<height {
                let start = y * width
                var sum = from[start] * Float(radius + 1)
                for x in 0..<radius { sum += from[start + min(x, width - 1)] }
                for x in 0..<width {
                    sum += from[start + min(x + radius, width - 1)]
                    rows[start + x] = sum * share
                    sum -= from[start + max(x - radius, 0)]
                }
            }
        }
        var sums = [Float](repeating: 0, count: width)
        for y in -radius..<radius { for x in 0..<width { sums[x] += rows[min(max(y, 0), height - 1) * width + x] } }
        for y in 0..<height {
            let next = min(y + radius, height - 1) * width, last = max(y - radius, 0) * width
            for x in 0..<width {
                sums[x] += rows[next + x]
                result[y * width + x] = sums[x] * share
                sums[x] -= rows[last + x]
            }
        }
        return result
    }
}

/// Shift, rotation and scale, measured from the centre of the picture. Lengths are in units of its longer side.
public struct Similarity: Equatable, Sendable {
    /// Scale times cosine and sine of the rotation.
    public var a = 1.0, b = 0.0
    public var x = 0.0, y = 0.0

    public init(a: Double = 1, b: Double = 0, x: Double = 0, y: Double = 0) {
        self.a = a
        self.b = b
        self.x = x
        self.y = y
    }

    public var scale: Double { (a * a + b * b).squareRoot() }

    func callAsFunction(_ px: Double, _ py: Double) -> (x: Double, y: Double) { (a * px - b * py + x, b * px + a * py + y) }

    /// First `inner`, then this one.
    func after(_ inner: Similarity) -> Similarity {
        let shift = self(inner.x, inner.y)
        return Similarity(a: a * inner.a - b * inner.b, b: a * inner.b + b * inner.a, x: shift.x, y: shift.y)
    }

    var inverse: Similarity {
        let d = a * a + b * b, ia = a / d, ib = -b / d
        return Similarity(a: ia, b: ib, x: -(ia * x - ib * y), y: -(ib * x + ia * y))
    }

    /// Largest movement anywhere in a picture of this size, in pixels.
    func largestShift(width: Int, height: Int) -> Double {
        let side = Double(max(width, height)), w = Double(width) / side / 2, h = Double(height) / side / 2
        return [(-w, -h), (w, -h), (-w, h), (w, h)].map { corner in
            let moved = self(corner.0, corner.1)
            return hypot(moved.x - corner.0, moved.y - corner.1) * side
        }.max()!
    }
}

/// Finds out where the content of one photo is in another one. Focusing changes the angle of view of most lenses,
/// and a tripod can move a little between two exposures.
public enum Registration {
    private static let largestScale = 0.12, largestMove = 0.08

    /// Maps positions in `reference` to positions in `moving`. `nil` if no plausible movement was found.
    public static func similarity(of moving: GrayImage, to reference: GrayImage) -> Similarity? {
        guard moving.width == reference.width, moving.height == reference.height, min(moving.width, moving.height) >= 32 else { return nil }
        var pyramid = [(reference: reference, moving: moving)]
        while min(pyramid[0].reference.width, pyramid[0].reference.height) >= 96 { pyramid.insert((pyramid[0].reference.half(), pyramid[0].moving.half()), at: 0) }
        var result = Similarity(), quality = (before: Double.infinity, after: Double.infinity)
        for level in pyramid {
            let radius = max(3, max(level.reference.width, level.reference.height) / 60)
            quality = refine(&result, moving: level.moving.normalized(radius: radius), reference: level.reference.normalized(radius: radius))
        }
        guard abs(result.scale - 1) <= largestScale, hypot(result.x, result.y) <= largestMove, abs(result.b) <= 0.1, quality.after.isFinite else { return nil }
        return quality.after < quality.before ? result : Similarity()
    }

    /// Gauss-Newton with the inverse compositional method of Baker and Matthews. Returns the mean squared difference before any movement and at the end.
    private static func refine(_ motion: inout Similarity, moving: GrayImage, reference: GrayImage) -> (before: Double, after: Double) {
        let width = reference.width, height = reference.height, side = Double(max(width, height)), border = 3
        let cx = Double(width - 1) / 2, cy = Double(height - 1) / 2
        // How each pixel of the reference reacts to a, b, x and y.
        var slopes = [SIMD4<Float>](repeating: .zero, count: width * height)
        var normal = [Double](repeating: 0, count: 16)
        reference.pixels.withUnsafeBufferPointer { r in
            for py in border..<height - border {
                let v = (Double(py) - cy) / side
                for px in border..<width - border {
                    let i = py * width + px, u = (Double(px) - cx) / side
                    let gx = Double(r[i + 1] - r[i - 1]) / 2 * side, gy = Double(r[i + width] - r[i - width]) / 2 * side
                    guard gx.isFinite, gy.isFinite else { continue }
                    let s = SIMD4<Float>(Float(gx * u + gy * v), Float(gy * u - gx * v), Float(gx), Float(gy))
                    slopes[i] = s
                    for m in 0..<4 { for n in m..<4 { normal[m * 4 + n] += Double(s[m] * s[n]) } }
                }
            }
        }
        for m in 0..<4 { for n in 0..<m { normal[m * 4 + n] = normal[n * 4 + m] } }

        func difference(_ motion: Similarity) -> (error: Double, gradient: [Double]) {
            var sum = 0.0, count = 0, gradient = SIMD4<Double>.zero
            moving.pixels.withUnsafeBufferPointer { m in
                reference.pixels.withUnsafeBufferPointer { r in
                    for py in border..<height - border {
                        let v = (Double(py) - cy) / side
                        var row = SIMD4<Float>.zero, rowSum: Float = 0
                        for px in border..<width - border {
                            let u = (Double(px) - cx) / side
                            let sx = Float((motion.a * u - motion.b * v + motion.x) * side + cx), sy = Float((motion.b * u + motion.a * v + motion.y) * side + cy)
                            guard sx >= 0, sy >= 0, sx < Float(width - 1), sy < Float(height - 1) else { continue }
                            let ix = Int(sx), iy = Int(sy), fx = sx - Float(ix), fy = sy - Float(iy), j = iy * width + ix, i = py * width + px
                            let top = m[j] + (m[j + 1] - m[j]) * fx, bottom = m[j + width] + (m[j + width + 1] - m[j + width]) * fx
                            let d = top + (bottom - top) * fy - r[i]
                            guard d.isFinite else { continue }
                            // Things that really moved must not pull the whole picture along.
                            let e = min(1.5, max(-1.5, d))
                            row += slopes[i] * e
                            rowSum += e * e
                            count += 1
                        }
                        gradient += SIMD4<Double>(row)
                        sum += Double(rowSum)
                    }
                }
            }
            return (count > width * height / 10 ? sum / Double(count) : .infinity, (0..<4).map { gradient[$0] })
        }

        let before = difference(Similarity()).error
        var best = difference(motion)
        for _ in 0..<40 {
            guard best.error.isFinite, let step = solve(normal, best.gradient) else { break }
            let next = motion.after(Similarity(a: 1 + step[0], b: step[1], x: step[2], y: step[3]).inverse), result = difference(next)
            guard result.error < best.error else { break }
            let isDone = best.error - result.error < 1e-6 * best.error
            motion = next
            best = result
            if isDone { break }
        }
        return (before, best.error)
    }

    /// Cholesky decomposition of a symmetric 4×4 matrix.
    private static func solve(_ matrix: [Double], _ right: [Double]) -> [Double]? {
        var l = [Double](repeating: 0, count: 16), y = [Double](repeating: 0, count: 4), x = y
        for i in 0..<4 {
            for j in 0...i {
                let sum = (0..<j).reduce(matrix[i * 4 + j]) { $0 - l[i * 4 + $1] * l[j * 4 + $1] }
                if i == j {
                    guard sum > 1e-12 else { return nil }
                    l[i * 4 + i] = sum.squareRoot()
                } else { l[i * 4 + j] = sum / l[j * 4 + j] }
            }
        }
        for i in 0..<4 { y[i] = (0..<i).reduce(right[i]) { $0 - l[i * 4 + $1] * y[$1] } / l[i * 4 + i] }
        for i in (0..<4).reversed() { x[i] = (i + 1..<4).reduce(y[i]) { $0 - l[$1 * 4 + i] * x[$1] } / l[i * 4 + i] }
        return x
    }
}
