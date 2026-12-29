import CameraCore
import Foundation

/// 3D LUT in .cube format. Red varies fastest in `rgba`, as in the file.
public struct CubeLUT: Equatable, Sendable {
    public let size: Int
    public let rgba: [Float]

    public enum ParseError: Error, Equatable, LocalizedError {
        case missingSize, unsupportedSize(Int), unsupported(String), malformedLine(Int), wrongEntryCount(expected: Int, found: Int)

        public var errorDescription: String? {
            switch self {
            case .missingSize: "The LUT has no LUT_3D_SIZE."
            case .unsupportedSize(let n): "LUT size \(n) is not supported (use 2 to 128)."
            case .unsupported(let what): "Not supported: \(what)."
            case .malformedLine(let n): "Line \(n) of the LUT is not readable."
            case .wrongEntryCount(let expected, let found): "The LUT has \(found) entries instead of \(expected)."
            }
        }
    }

    /// A neutral view of Canon Log 3 with Cinema Gamut on a normal display.
    public static let canonLog3ToRec709 = viewing(.canonLog3, .cinemaGamut)

    /// A neutral view of log and HDR signals on a normal display. Highlights roll off instead of clipping.
    /// Calculated from the published curves and primaries, so it looks similar to Canon's own LUTs, but not the same.
    public static func viewing(_ curve: SignalCurve, _ space: SignalSpace) -> CubeLUT {
        let size = curve == .canonLog3 ? 33 : 49, steps = (0..<size).map { curve.light(ofLevel: Double($0) / Double(size - 1)) }, matrix = space.toRec709
        func display(_ light: Double) -> Float {
            let light = max(0, light), knee = 0.5
            let soft = light <= knee ? light : knee + (1 - knee) * (1 - exp(-(light - knee) / (1 - knee)))
            return Float(min(1, max(0, SignalCurve.rec709.level(ofLight: soft))))
        }
        var values: [Float] = []
        values.reserveCapacity(size * size * size * 4)
        for b in steps { for g in steps { for r in steps { values += matrix.map { display($0[0] * r + $0[1] * g + $0[2] * b) } + [1] } } }
        return CubeLUT(size: size, rgba: values)
    }

    /// Four values for each entry, with red varying fastest.
    public init(size: Int, rgba: [Float]) {
        precondition((2...128).contains(size) && rgba.count == size * size * size * 4)
        self.size = size
        self.rgba = rgba
    }

    /// The file that other programs read. `comments` are written at the top.
    public func text(title: String, comments: [String] = []) -> String {
        let plain = title.filter { $0 != "\"" && !$0.isNewline }
        var lines = comments.flatMap { $0.split(whereSeparator: \.isNewline).map { "# \($0)" } } + ["TITLE \"\(plain)\"", "LUT_3D_SIZE \(size)"]
        lines.reserveCapacity(lines.count + rgba.count / 4)
        for i in stride(from: 0, to: rgba.count, by: 4) { lines.append("\(Self.number(rgba[i])) \(Self.number(rgba[i + 1])) \(Self.number(rgba[i + 2]))") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Six decimals without exponents, which some programs cannot read, and quicker than a format string.
    private static func number(_ value: Float) -> String {
        let millionths = Int((Double(value.isFinite ? min(100, max(-100, value)) : 0) * 1_000_000).rounded()), digits = String(abs(millionths) % 1_000_000)
        return (millionths < 0 ? "-" : "") + "\(abs(millionths) / 1_000_000)." + String(repeating: "0", count: 6 - digits.count) + digits
    }

    /// Red, green and blue between the entries, as the graphics chip reads them.
    public func color(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
        let last = Float(size - 1), p = SIMD3(r, g, b).clamped(lowerBound: .zero, upperBound: .one) * last
        let low = SIMD3<Int>(min(size - 2, Int(p.x)), min(size - 2, Int(p.y)), min(size - 2, Int(p.z)))
        let f = p - SIMD3<Float>(Float(low.x), Float(low.y), Float(low.z))
        var sum = SIMD3<Float>.zero
        for corner in 0..<8 {
            let dr = corner & 1, dg = corner >> 1 & 1, db = corner >> 2, i = (((low.z + db) * size + low.y + dg) * size + low.x + dr) * 4
            let weight = (dr == 1 ? f.x : 1 - f.x) * (dg == 1 ? f.y : 1 - f.y) * (db == 1 ? f.z : 1 - f.z)
            sum += SIMD3(rgba[i], rgba[i + 1], rgba[i + 2]) * weight
        }
        return sum
    }

    /// One LUT that does the same as this one and then the other, mixed in with `strength`.
    public func followed(by other: CubeLUT, strength: Float = 1) -> CubeLUT {
        var values = rgba
        for i in stride(from: 0, to: values.count, by: 4) {
            let color = SIMD3(values[i], values[i + 1], values[i + 2]), result = color + (other.color(color.x, color.y, color.z) - color) * strength
            for c in 0..<3 { values[i + c] = result[c] }
        }
        return CubeLUT(size: size, rgba: values)
    }

    public init(parsing text: String) throws { try self.init(parsing: Data(text.utf8)) }

    /// Numbers are read directly from the bytes, because large LUTs have more than two million lines.
    public init(parsing data: Data) throws {
        var size: Int?
        var values: [Float] = []
        let bytes = [UInt8](data) + [10, 0]
        try bytes.withUnsafeBufferPointer { buffer in
            let text = UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: CChar.self)
            // Some editors put a byte order mark in front.
            var start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0, number = 0
            while start < buffer.count - 1 {
                number += 1
                var end = start
                while buffer[end] != 10 && buffer[end] != 13 { end += 1 }
                defer { start = buffer[end] == 13 && buffer[end + 1] == 10 ? end + 2 : end + 1 }
                var first = start
                while first < end && (buffer[first] == 32 || buffer[first] == 9) { first += 1 }
                guard first < end else { continue }
                // Digits, sign or decimal point: a line with three values.
                if (48...57).contains(buffer[first]) || [43, 45, 46].contains(buffer[first]) {
                    var position = text + first
                    for _ in 0..<3 {
                        var next: UnsafeMutablePointer<CChar>?
                        values.append(strtof(position, &next))
                        guard let next, next > UnsafeMutablePointer(mutating: position), UnsafePointer(next) <= text + end else { throw ParseError.malformedLine(number) }
                        position = UnsafePointer(next)
                    }
                    guard (position - text..<end).allSatisfy({ buffer[$0] == 32 || buffer[$0] == 9 }) else { throw ParseError.malformedLine(number) }
                    values.append(1)
                } else if let announced = try Self.keyword(String(decoding: buffer[first..<end], as: UTF8.self), line: number) {
                    size = announced
                    values.reserveCapacity(announced * announced * announced * 4)
                }
            }
        }
        guard let size else { throw ParseError.missingSize }
        let expected = size * size * size
        guard values.count == expected * 4 else { throw ParseError.wrongEntryCount(expected: expected, found: values.count / 4) }
        self.size = size
        rgba = values
    }

    /// Returns the size if this line announces it.
    private static func keyword(_ line: String, line number: Int) throws -> Int? {
        let parts = line.split(whereSeparator: \.isWhitespace), values = parts.dropFirst().map { Float($0) }
        guard let word = parts.first else { return nil }
        switch word {
        case "LUT_3D_SIZE":
            guard parts.count == 2, let size = Int(parts[1]) else { throw ParseError.malformedLine(number) }
            guard (2...128).contains(size) else { throw ParseError.unsupportedSize(size) }
            return size
        case "LUT_1D_SIZE": throw ParseError.unsupported("1D LUT")
        case "DOMAIN_MIN": if values != [0, 0, 0] { throw ParseError.unsupported("domain other than 0 to 1") }
        case "DOMAIN_MAX": if values != [1, 1, 1] { throw ParseError.unsupported("domain other than 0 to 1") }
        case "LUT_3D_INPUT_RANGE": if values != [0, 1] { throw ParseError.unsupported("domain other than 0 to 1") }
        default: if !line.hasPrefix("#") && !line.hasPrefix("TITLE") { throw ParseError.malformedLine(number) }
        }
        return nil
    }
}
