import Foundation

/// Contrast to start from. The sliders are added to it.
public enum ToneProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case linear = "Linear", standard = "Standard", soft = "Soft", hard = "Hard", flat = "Flat"
    public var id: Self { self }

    var contrast: Double { switch self { case .linear: 0; case .standard: 0.3; case .soft: 0.12; case .hard: 0.55; case .flat: -0.3 } }
    var rolloff: Double { switch self { case .linear: 0; case .standard, .hard: 0.25; case .soft: 0.45; case .flat: 0.2 } }
}

/// Where the color balance comes from.
public enum FilmBalance: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Only the film's data sheet. The light of the scene stays as it was: a sunset stays warm.
    case film = "Film"
    /// Makes the average of the picture neutral.
    case auto = "Auto"
    /// Half way between the two.
    case mixed = "Mixed"
    public var id: Self { self }
}

/// What a film frame looks like, apart from the adjustments: measured in the picture.
public struct FilmAnalysis: Codable, Equatable, Sendable {
    /// Logarithm of the exposure that becomes black and white.
    public var black: Double, white: Double
    /// What has to be added to the exposure of red, green and blue to make the average neutral.
    public var neutral: [Double]

    public init(black: Double, white: Double, neutral: [Double] = [0, 0, 0]) {
        (self.black, self.white, self.neutral) = (black, white, neutral)
    }

    /// One analysis for a whole roll. Every frame keeps its own brightness then, as on a contact sheet.
    public static func roll(_ frames: [FilmAnalysis]) -> FilmAnalysis? {
        guard !frames.isEmpty else { return nil }
        func median(_ values: [Double]) -> Double { let sorted = values.sorted(); return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2 }
        return FilmAnalysis(black: median(frames.map(\.black)), white: median(frames.map(\.white)), neutral: (0..<3).map { c in median(frames.map { $0.neutral[c] }) })
    }

    var isUsable: Bool { black.isFinite && white.isFinite && white - black > 0.01 && neutral.count == 3 && neutral.allSatisfy(\.isFinite) }
}

/// The part of the photo that is kept: first straightened around its middle, then cropped, then mirrored.
public struct FilmFrame: Codable, Equatable, Sendable {
    /// Shares of the width and height, from the top left.
    public var x = 0.0, y = 0.0, width = 1.0, height = 1.0
    /// Degrees clockwise.
    public var angle = 0.0

    public init(x: Double = 0, y: Double = 0, width: Double = 1, height: Double = 1, angle: Double = 0) {
        (self.x, self.y, self.width, self.height, self.angle) = (x, y, width, height, angle)
    }

    /// The same place after the photo has been turned by quarters, clockwise.
    public func turned(_ quarters: Int) -> FilmFrame {
        (0..<((quarters % 4 + 4) % 4)).reduce(self) { frame, _ in FilmFrame(x: 1 - frame.y - frame.height, y: frame.x, width: frame.height, height: frame.width, angle: frame.angle) }
    }

    public static let full = FilmFrame()

    /// Inside the photo, and never too small to see.
    public var valid: FilmFrame {
        guard [x, y, width, height, angle].allSatisfy(\.isFinite) else { return .full }
        let w = min(1, max(0.05, width)), h = min(1, max(0.05, height))
        return FilmFrame(x: min(1 - w, max(0, x)), y: min(1 - h, max(0, y)), width: w, height: h, angle: min(45, max(-45, angle)))
    }

    /// Pixels of the kept part in a photo of this size.
    public func pixels(_ photoWidth: Int, _ photoHeight: Int) -> (x: Int, y: Int, width: Int, height: Int) {
        let f = valid, left = Int((f.x * Double(photoWidth)).rounded()), top = Int((f.y * Double(photoHeight)).rounded())
        return (left, top, max(1, min(photoWidth - left, Int((f.width * Double(photoWidth)).rounded()))), max(1, min(photoHeight - top, Int((f.height * Double(photoHeight)).rounded()))))
    }
}

/// Everything needed to turn a photo of film into a finished picture. The photo itself is never changed.
public struct FilmRecipe: Codable, Equatable, Sendable {
    /// A color for one part of the brightness range, from -100 to 100.
    public struct Tint: Codable, Equatable, Sendable {
        public var warmth: Double, magenta: Double
        public init(warmth: Double = 0, magenta: Double = 0) { (self.warmth, self.magenta) = (warmth, magenta) }
        static let none = Tint()
    }

    public var kind: FilmKind
    public var stock: String
    /// Light through unexposed film, or through the clear edge of a slide: red, green and blue, linear. `nil` until it has been measured.
    public var base: [Double]?
    public var analysis: FilmAnalysis?
    public var balance = FilmBalance.film
    public var profile = ToneProfile.standard
    /// In stops.
    public var exposure = 0.0
    /// All others go from -100 to 100.
    public var brightness = 0.0, contrast = 0.0, lights = 0.0, darks = 0.0, whites = 0.0, blacks = 0.0
    /// From 0 to 100.
    public var softHighlights = 0.0, softShadows = 0.0
    public var temperature = 0.0, tint = 0.0
    public var saturation = 0.0
    /// Undoes the mixing of colors by the overlapping filters of the camera, before the tone curve. From 0 to 100.
    public var separation = 0.0
    public var shadowColor = Tint.none, midColor = Tint.none, highlightColor = Tint.none
    /// Photographed from the shiny side.
    public var isMirrored = false
    public var frame = FilmFrame.full
    /// The frame is still to be found when the photo is measured. Afterwards it only changes by hand.
    public var findsFrame = false
    /// Share of each side that the analysis leaves out, because film edges and holder are not part of the picture.
    public var border = 0.08

    public init(kind: FilmKind = .colorNegative, stock: String? = nil) {
        self.kind = kind
        self.stock = stock ?? FilmStock.generic(kind).id
        if kind == .slide { profile = .linear }
    }

    public var film: FilmStock { FilmStock.find(stock, kind: kind) }

    /// The adjustments of another recipe. What was measured in this photo stays.
    public func adjusted(like other: FilmRecipe) -> FilmRecipe {
        var result = other
        (result.base, result.frame, result.findsFrame) = (base ?? other.base, frame, findsFrame)
        // Exposures are only comparable on the same film.
        result.analysis = stock == other.stock && kind == other.kind ? analysis ?? other.analysis : nil
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case kind, stock, base, analysis, balance, profile, exposure, brightness, contrast, lights, darks, whites, blacks, softHighlights, softShadows
        case temperature, tint, saturation, separation, shadowColor, midColor, highlightColor, isMirrored, frame, findsFrame, border
    }

    /// Entries that are missing or not understood get their standard value, so recipes of other versions can be read.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Never fails, because the record of a whole folder would be lost with it.
        self.init(kind: (try? values.decode(FilmKind.self, forKey: .kind)) ?? .colorNegative, stock: try? values.decode(String.self, forKey: .stock))
        func read<Value: Decodable>(_ key: CodingKeys, _ target: inout Value) { if let value = try? values.decode(Value.self, forKey: key) { target = value } }
        func number(_ key: CodingKeys, _ target: inout Double, _ range: ClosedRange<Double> = -100...100) {
            if let value = try? values.decode(Double.self, forKey: key), value.isFinite { target = min(range.upperBound, max(range.lowerBound, value)) }
        }
        base = (try? values.decode([Double].self, forKey: .base)).flatMap { $0.count == 3 && $0.allSatisfy { $0.isFinite && $0 > 0 } ? $0 : nil }
        analysis = (try? values.decode(FilmAnalysis.self, forKey: .analysis)).flatMap { $0.isUsable ? $0 : nil }
        read(.balance, &balance); read(.profile, &profile); read(.isMirrored, &isMirrored); read(.frame, &frame); read(.findsFrame, &findsFrame)
        frame = frame.valid
        number(.exposure, &exposure, -5...5); number(.border, &border, 0...0.4)
        number(.brightness, &brightness); number(.contrast, &contrast); number(.lights, &lights); number(.darks, &darks); number(.whites, &whites); number(.blacks, &blacks)
        number(.softHighlights, &softHighlights, 0...100); number(.softShadows, &softShadows, 0...100); number(.separation, &separation, 0...100)
        number(.temperature, &temperature); number(.tint, &tint); number(.saturation, &saturation)
        read(.shadowColor, &shadowColor); read(.midColor, &midColor); read(.highlightColor, &highlightColor)
    }
}
