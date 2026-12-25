import CameraCore
import Foundation

/// A photo of film with linear values, small enough to measure and to show again after every change.
public struct FilmImage: Sendable {
    public let width: Int, height: Int
    /// Red, green and blue with the primaries of Rec. 2020.
    public let pixels: [SIMD3<Float>]

    public init(width: Int, height: Int, pixels: [SIMD3<Float>]) {
        precondition(width > 0 && height > 0 && pixels.count == width * height)
        (self.width, self.height, self.pixels) = (width, height, pixels)
    }

    private static let decoded: [Float] = (0..<256).map { Float(FilmModel.decode(Double($0) / 255)) }

    /// From an sRGB picture, such as a frame of the live view. `step` leaves out pixels.
    public init(_ frame: PixelFrame, step: Int = 1) {
        let width = (frame.width + step - 1) / step, height = (frame.height + step - 1) / step
        var pixels: [SIMD3<Float>] = []
        pixels.reserveCapacity(width * height)
        frame.bgra.withUnsafeBufferPointer { bytes in
            for y in stride(from: 0, to: frame.height, by: step) { for x in stride(from: 0, to: frame.width, by: step) {
                let i = (y * frame.width + x) * 4
                pixels.append(FilmModel.wide(SIMD3(Self.decoded[Int(bytes[i + 2])], Self.decoded[Int(bytes[i + 1])], Self.decoded[Int(bytes[i])])))
            } }
        }
        self.init(width: width, height: height, pixels: pixels)
    }

    /// Straightened, cropped and mirrored as the recipe says.
    public func framed(_ frame: FilmFrame, mirrored: Bool = false) -> FilmImage {
        let frame = frame.valid, part = frame.pixels(width, height)
        guard frame != .full || mirrored else { return self }
        let angle = frame.angle * .pi / 180, c = Float(cos(angle)), s = Float(sin(angle)), cx = Float(width) / 2, cy = Float(height) / 2
        let result = [SIMD3<Float>](unsafeUninitializedCapacity: part.width * part.height) { out, count in
            let target = Values(pointer: out.baseAddress!), bands = min(part.height, 32)
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                for y in (part.height * band / bands)..<(part.height * (band + 1) / bands) { for x in 0..<part.width {
                    let column = part.x + (mirrored ? part.width - 1 - x : x), row = part.y + y
                    let value: SIMD3<Float>
                    if frame.angle == 0 { value = pixels[row * width + column] } else {
                        // Turned clockwise: a point of the result was before at the place turned back.
                        let dx = Float(column) + 0.5 - cx, dy = Float(row) + 0.5 - cy
                        value = sample(c * dx + s * dy + cx - 0.5, c * dy - s * dx + cy - 0.5)
                    }
                    target.pointer[y * part.width + x] = value
                } }
            }
            count = part.width * part.height
        }
        return FilmImage(width: part.width, height: part.height, pixels: result)
    }

    private struct Values: @unchecked Sendable { let pointer: UnsafeMutablePointer<SIMD3<Float>> }

    private func sample(_ x: Float, _ y: Float) -> SIMD3<Float> {
        let x = min(Float(width - 1), max(0, x)), y = min(Float(height - 1), max(0, y))
        let x0 = min(width - 2, Int(x)), y0 = min(height - 2, Int(y))
        guard x0 >= 0, y0 >= 0 else { return pixels[Int(y) * width + Int(x)] }
        let fx = x - Float(x0), fy = y - Float(y0), i = y0 * width + x0
        let top = pixels[i] + (pixels[i + 1] - pixels[i]) * fx, bottom = pixels[i + width] + (pixels[i + width + 1] - pixels[i + width]) * fx
        return top + (bottom - top) * fy
    }

    /// The finished picture for the viewer.
    public func developed(_ model: FilmModel) -> PixelFrame {
        let bytes = [UInt8](unsafeUninitializedCapacity: width * height * 4) { out, count in
            let target = Bytes(pointer: out.baseAddress!), bands = min(height, 32)
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                for y in (height * band / bands)..<(height * (band + 1) / bands) { for x in 0..<width {
                    let color = model.display(pixels[y * width + x]) * 255 + 0.5, i = (y * width + x) * 4
                    target.pointer[i] = UInt8(color.z)
                    target.pointer[i + 1] = UInt8(color.y)
                    target.pointer[i + 2] = UInt8(color.x)
                    target.pointer[i + 3] = 255
                } }
            }
            count = width * height * 4
        }
        return PixelFrame(width: width, height: height, bgra: bytes)
    }

    /// The photo as it is, only encoded for the display.
    public var original: PixelFrame {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for (i, wide) in pixels.enumerated() { let p = FilmModel.narrow(wide); for c in 0..<3 { bytes[i * 4 + 2 - c] = UInt8(min(1, max(0, FilmModel.encode(Double(p[c])))) * 255 + 0.5) } }
        return PixelFrame(width: width, height: height, bgra: bytes)
    }

    private struct Bytes: @unchecked Sendable { let pointer: UnsafeMutablePointer<UInt8> }

    /// Average of an area. `x` and `y` run from 0 to 1, `radius` is a share of the longer side.
    public func average(x: Double, y: Double, radius: Double = 0.006) -> SIMD3<Float> {
        let r = max(1, Int(Double(max(width, height)) * radius)), cx = min(width - 1, max(0, Int(x * Double(width)))), cy = min(height - 1, max(0, Int(y * Double(height))))
        var sum = SIMD3<Float>.zero, count: Float = 0
        for y in max(0, cy - r)...min(height - 1, cy + r) { for x in max(0, cx - r)...min(width - 1, cx + r) {
            sum += pixels[y * width + x]
            count += 1
        } }
        return sum / count
    }
}

public enum FilmAnalyzer {
    /// Light through unexposed film, found without help: the brightest place that can be film.
    ///
    /// On color negatives, the bare light table next to the film is brighter, but it has no orange mask. On other film nothing tells
    /// the two apart, so the table must not be in the picture, or the base has to be picked by hand.
    public static func base(of image: FilmImage, kind: FilmKind) -> [Double]? {
        let step = max(1, image.pixels.count / 60_000)
        var film: [SIMD3<Float>] = []
        for index in stride(from: 0, to: image.pixels.count, by: step) {
            let p = image.pixels[index]
            // Clipped places say nothing about their color.
            guard p.min() > 0.0005, p.max() < 0.995 else { continue }
            if kind == .colorNegative, log10(p.x / p.z) < 0.2 || p.x < p.y { continue }
            film.append(p)
        }
        guard film.count > 50 else { return nil }
        film.sort { $0.sum() < $1.sum() }
        // The very brightest are dust, scratches and sprocket edges.
        let best = film[Int(Double(film.count) * 0.985)..<max(Int(Double(film.count) * 0.985) + 1, Int(Double(film.count) * 0.997))]
        let mean = best.reduce(SIMD3<Float>.zero, +) / Float(best.count)
        return (0..<3).map { Double(mean[$0]) }
    }

    /// The picture between the edges of the film: everything that is neither clear film nor the dark holder. `nil` if no edge can be seen.
    public static func frame(of image: FilmImage, base: [Double], kind: FilmKind) -> FilmFrame? {
        let step = max(1, max(image.width, image.height) / 600), w = image.width / step, h = image.height / step
        guard w > 20, h > 20 else { return nil }
        // Clear film and the bare table are bright, the holder is almost black. On slides the mount is black, and clear parts belong to the picture.
        // Deep shadows of a negative are almost clear too, so the limit is close.
        let limit = kind.isNegative ? 0.02 : -1
        func isEdge(_ x: Int, _ y: Int) -> Bool {
            let p = image.pixels[y * step * image.width + x * step]
            let d = (0..<3).map { -log10(max(1e-6, Double(p[$0]) / base[$0])) }, mean = d.reduce(0, +) / 3
            return mean < limit || mean > 3.2
        }
        func share(_ count: Int, _ edge: (Int) -> Bool) -> Double { Double((0..<count).count(where: edge)) / Double(count) }
        func border(_ count: Int, _ line: (Int) -> Double) -> Int {
            // Up to a third of the picture. A line belongs to the edge if most of it does.
            var last = 0
            for i in 0..<(count / 3) where line(i) > 0.7 { last = i + 1 }
            return last
        }
        let left = border(w) { x in share(h) { isEdge(x, $0) } }, right = border(w) { x in share(h) { isEdge(w - 1 - x, $0) } }
        let top = border(h) { y in share(w) { isEdge($0, y) } }, bottom = border(h) { y in share(w) { isEdge($0, h - 1 - y) } }
        guard left + right + top + bottom > 0 else { return nil }
        // A little inside, because the edge of a frame is never quite straight.
        func inset(_ value: Int, _ count: Int) -> Double { value == 0 ? 0 : (Double(value) + Double(count) * 0.006) / Double(count) }
        let x = inset(left, w), y = inset(top, h)
        return FilmFrame(x: x, y: y, width: 1 - x - inset(right, w), height: 1 - y - inset(bottom, h)).valid
    }

    /// Black, white and the average color of the picture inside the border.
    public static func analyze(_ image: FilmImage, _ recipe: FilmRecipe, base: [Double]? = nil) -> FilmAnalysis? {
        let model = FilmModel(recipe, base: base), film = recipe.film
        // A cropped picture has no edges any more.
        let border = recipe.frame == .full ? recipe.border : 0.01
        let dx = Int(Double(image.width) * border), dy = Int(Double(image.height) * border)
        let step = max(1, Int((Double((image.width - 2 * dx) * (image.height - 2 * dy)) / 60_000).squareRoot()))
        var values: [SIMD3<Float>] = []
        for y in stride(from: dy, to: image.height - dy, by: step) { for x in stride(from: dx, to: image.width - dx, by: step) { values.append(model.exposure(image.pixels[y * image.width + x])) } }
        guard values.count > 100 else { return nil }
        let gray = values.map { ($0 * FilmModel.luma).sum() }.sorted()
        func percentile(_ share: Double) -> Double { Double(gray[min(gray.count - 1, Int(Double(gray.count) * share))]) }
        var low = percentile(0.004), high = percentile(0.996)
        if film.kind == .slide {
            // The clear base is white, and only the depth of the blacks depends on the slide.
            high = max(high, -0.15)
            low = min(low, high - 1.5)
        } else if high - low < 0.5 {
            // Fog or a grey wall: stretching it to the full range would only show grain.
            let middle = (high + low) / 2
            (low, high) = (middle - 0.25, middle + 0.25)
        }
        // Only the middle of the range: shadows without detail and lamps have no color to go by.
        let floor = Float(low + (high - low) * 0.15), ceiling = Float(low + (high - low) * 0.9)
        var sum = SIMD3<Double>.zero, count = 0.0
        for value in values {
            let level = (value * FilmModel.luma).sum()
            guard level > floor, level < ceiling else { continue }
            sum += SIMD3<Double>(value)
            count += 1
        }
        let mean = count > 0 ? sum / count : .zero, green = mean.y
        return FilmAnalysis(black: low, white: high, neutral: (0..<3).map { min(0.6, max(-0.6, green - mean[$0])) })
    }

    /// The recipe with everything measured that is still missing.
    public static func prepare(_ recipe: FilmRecipe, _ image: FilmImage) -> FilmRecipe {
        var result = recipe
        if result.base == nil {
            // Without clear film in the picture, the thinnest place has to do.
            result.base = base(of: image, kind: recipe.kind) ?? brightest(image)
        }
        if result.findsFrame {
            result.findsFrame = false
            if let base = result.base, let frame = frame(of: image, base: base, kind: recipe.kind) { result.frame = frame }
        }
        if result.analysis == nil { result.analysis = analyze(image.framed(result.frame), result) }
        return result
    }

    private static func brightest(_ image: FilmImage) -> [Double] {
        let step = max(1, image.pixels.count / 60_000), sample = stride(from: 0, to: image.pixels.count, by: step).map { image.pixels[$0] }
        return (0..<3).map { c in let sorted = sample.map { $0[c] }.sorted(); return max(1e-4, Double(sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.995))])) }
    }

    /// Temperature and tint that make a place neutral.
    public static func neutral(_ light: SIMD3<Float>, _ recipe: FilmRecipe, base: [Double]? = nil, analysis: FilmAnalysis? = nil) -> (temperature: Double, tint: Double) {
        let x = FilmModel(recipe, base: base).exposure(light), analysis = analysis ?? recipe.analysis
        let share = switch recipe.balance { case .film: 0.0; case .mixed: 0.5; case .auto: 1.0 }
        let r = Double(x.x) + (analysis?.neutral[0] ?? 0) * share, g = Double(x.y) + (analysis?.neutral[1] ?? 0) * share, b = Double(x.z) + (analysis?.neutral[2] ?? 0) * share
        // The reverse of the offsets for temperature and tint: r + w/2 + m/2 = g − m = b − w + m/2.
        let w = (b - r) / 1.5, m = (g - r - w / 2) / 1.5
        return (min(100, max(-100, w / 0.3 * 100)), min(100, max(-100, m / 0.2 * 100)))
    }
}
