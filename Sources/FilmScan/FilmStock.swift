import Foundation

public enum FilmKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case colorNegative = "Color Negative", blackAndWhite = "B&W Negative", slide = "Slide"
    public var id: Self { self }
    public var isNegative: Bool { self != .slide }
}

/// How a film answers to light, as far as its data sheet says.
///
/// Every layer has its own curve: `base + slope · toe · ln(1 + e^((x − start) / toe))`, with x as the logarithm of the exposure.
/// Data sheets show the answer to neutral daylight. Undoing the curve of each layer therefore gives the same value in all three
/// for a neutral subject, from the shadows to the highlights. One curve for all layers cannot do that, because their slopes differ.
public struct FilmStock: Identifiable, Equatable, Sendable {
    public struct Layer: Equatable, Sendable {
        /// Density of unexposed film. For color negatives this is the orange mask.
        public let base: Double
        public let slope: Double
        /// How gradually the curve begins, and where its straight part would meet the base.
        public let toe: Double, start: Double

        init(_ base: Double, _ slope: Double, _ toe: Double, _ start: Double) {
            (self.base, self.slope, self.toe, self.start) = (base, slope, toe, start)
        }

        /// Share of the full slope from which on the toe can be undone.
        private static let flattest = 0.25
        /// The density above the base that belongs to it. With less, the film has seen almost nothing.
        var reliable: Double { -slope * toe * log(1 - Self.flattest) }

        public func density(_ exposure: Double) -> Double {
            let t = (exposure - start) / toe
            return base + slope * toe * (t > 30 ? t : log1p(exp(t)))
        }

        /// The exposure behind a density above the base. Where the toe gets too flat it is continued as a line, because it would only raise noise.
        public func exposure(above density: Double) -> Double {
            guard density > reliable else { return start + toe * log(Self.flattest / (1 - Self.flattest)) + (density - reliable) / (slope * Self.flattest) }
            let t = density / (slope * toe)
            return start + toe * (t > 30 ? t : log(expm1(t)))
        }
    }

    public let id: String
    public let maker: String
    public let name: String
    public let kind: FilmKind
    /// Red, green and blue. All the same for black and white film. Not used for slides.
    public let layers: [Layer]
    /// Slides: how much denser each layer is than it should be for a neutral grey.
    public let excess: [Double]
    /// Data sheet the numbers were read from, `nil` for the general profiles.
    public let source: String?

    private init(_ maker: String, _ name: String, _ kind: FilmKind, _ layers: [Layer], excess: [Double] = [1, 1, 1], source: String? = nil) {
        id = source == nil && maker.isEmpty ? "generic-\(kind.rawValue)" : "\(maker) \(name)"
        self.maker = maker
        self.name = name
        self.kind = kind
        self.layers = layers.count == 1 ? [layers[0], layers[0], layers[0]] : layers
        self.excess = excess
        self.source = source
    }

    public var title: String { maker.isEmpty ? name : "\(maker) \(name)" }

    private static func negative(_ maker: String, _ name: String, _ source: String, _ r: Layer, _ g: Layer, _ b: Layer) -> FilmStock {
        FilmStock(maker, name, .colorNegative, [r, g, b], source: source)
    }

    /// The average of the eighteen C-41 films below.
    public static let genericColor = FilmStock("", "Other color negative", .colorNegative, [Layer(0.26, 0.605, 0.197, -2.518), Layer(0.64, 0.613, 0.165, -2.560), Layer(0.89, 0.670, 0.168, -2.582)])
    public static let genericBlackAndWhite = FilmStock("", "Other black & white", .blackAndWhite, [Layer(0.25, 0.65, 0.25, -2.5)])
    public static let genericSlide = FilmStock("", "Other slide film", .slide, [])

    public static let all: [FilmStock] = [
        genericColor,
        negative("Kodak", "Portra 160", "E-4051", Layer(0.20, 0.534, 0.167, -2.229), Layer(0.62, 0.547, 0.110, -2.301), Layer(0.85, 0.605, 0.117, -2.374)),
        negative("Kodak", "Portra 400", "E-4050", Layer(0.23, 0.544, 0.156, -2.671), Layer(0.65, 0.554, 0.113, -2.718), Layer(0.87, 0.636, 0.129, -2.846)),
        negative("Kodak", "Portra 800", "E-4040", Layer(0.30, 0.520, 0.187, -2.912), Layer(0.70, 0.533, 0.126, -3.028), Layer(1.01, 0.608, 0.194, -2.922)),
        negative("Kodak", "Ektar 100", "E-4046", Layer(0.21, 0.572, 0.151, -2.070), Layer(0.64, 0.575, 0.115, -2.110), Layer(0.86, 0.664, 0.122, -2.222)),
        negative("Kodak", "Gold 200", "E-7022", Layer(0.25, 0.540, 0.166, -2.377), Layer(0.66, 0.556, 0.158, -2.442), Layer(0.98, 0.609, 0.091, -2.358)),
        negative("Kodak", "UltraMax 400", "E-7023", Layer(0.28, 0.518, 0.201, -2.757), Layer(0.69, 0.540, 0.151, -2.836), Layer(0.97, 0.601, 0.199, -2.779)),
        negative("Kodak", "Vision3 250D", "H-1-5207", Layer(0.18, 0.472, 0.232, -2.795), Layer(0.58, 0.555, 0.233, -2.770), Layer(0.85, 0.537, 0.195, -2.764)),
        negative("Fujifilm", "C200", "AF3-0249E", Layer(0.11, 0.623, 0.372, -2.566), Layer(0.42, 0.645, 0.250, -2.620), Layer(0.73, 0.668, 0.206, -2.661)),
        negative("Fujifilm", "Superia X-TRA 400", "AF3-0217E", Layer(0.12, 0.622, 0.320, -2.819), Layer(0.45, 0.670, 0.199, -2.819), Layer(0.73, 0.703, 0.150, -2.771)),
        negative("Fujifilm", "Pro 400H", "AF3-176E", Layer(0.17, 0.610, 0.208, -2.321), Layer(0.68, 0.567, 0.159, -2.410), Layer(0.95, 0.534, 0.151, -2.485)),
        negative("Agfa", "Optima 100", "F-PF-E3", Layer(0.25, 0.646, 0.208, -2.244), Layer(0.66, 0.655, 0.212, -2.250), Layer(0.91, 0.706, 0.212, -2.264)),
        negative("Agfa", "Optima 200", "F-PF-E3", Layer(0.24, 0.571, 0.226, -2.513), Layer(0.63, 0.575, 0.170, -2.534), Layer(0.81, 0.620, 0.218, -2.565)),
        negative("Agfa", "Optima 400", "F-PF-E3", Layer(0.40, 0.629, 0.162, -2.751), Layer(0.79, 0.641, 0.175, -2.752), Layer(1.07, 0.694, 0.200, -2.759)),
        negative("Agfa", "Portrait 160", "F-PF-E3", Layer(0.25, 0.537, 0.226, -2.263), Layer(0.58, 0.589, 0.236, -2.293), Layer(0.74, 0.646, 0.245, -2.396)),
        negative("Agfa", "Ultra 100", "F-AF-E6", Layer(0.22, 0.640, 0.199, -2.264), Layer(0.63, 0.645, 0.197, -2.275), Layer(0.88, 0.694, 0.196, -2.291)),
        negative("Agfa", "Vista 100", "F-AF-E6", Layer(0.24, 0.647, 0.171, -2.293), Layer(0.62, 0.646, 0.194, -2.378), Layer(0.88, 0.757, 0.147, -2.434)),
        negative("Agfa", "Vista 200", "F-AF-E6", Layer(0.34, 0.712, 0.138, -2.488), Layer(0.65, 0.694, 0.205, -2.504), Layer(0.94, 0.755, 0.196, -2.509)),
        negative("Agfa", "Vista 400", "F-AF-E6", Layer(0.41, 0.671, 0.095, -2.813), Layer(0.72, 0.649, 0.119, -2.826), Layer(0.99, 0.741, 0.074, -2.836)),
        negative("Agfa", "Vista 800", "F-AF-E6", Layer(0.37, 0.752, 0.195, -3.034), Layer(0.67, 0.747, 0.130, -3.029), Layer(0.91, 0.820, 0.181, -3.061)),
        genericBlackAndWhite,
        FilmStock("Kodak", "Tri-X 400", .blackAndWhite, [Layer(0.16, 0.637, 0.205, -2.708)], source: "F-4017"),
        FilmStock("Agfa", "APX 100", .blackAndWhite, [Layer(0.30, 0.744, 0.291, -2.203)], source: "F-PF-E3"),
        FilmStock("Agfa", "APX 400", .blackAndWhite, [Layer(0.14, 0.694, 0.336, -2.589)], source: "F-PF-E3"),
        genericSlide,
        FilmStock("Kodak", "Ektachrome E100", .slide, [], source: "E-4000"),
        // A neutral grey on Kodachrome has more red and less blue density than on other slides. Scanned without this, its shadows turn blue.
        FilmStock("Kodak", "Kodachrome", .slide, [], excess: [1.13, 1, 0.95], source: "H-1-7267"),
    ]

    public static func generic(_ kind: FilmKind) -> FilmStock {
        switch kind { case .colorNegative: genericColor; case .blackAndWhite: genericBlackAndWhite; case .slide: genericSlide }
    }

    /// Falls back to the general profile, so a recipe made with a newer version can still be used.
    public static func find(_ id: String, kind: FilmKind) -> FilmStock { all.first { $0.id == id && $0.kind == kind } ?? generic(kind) }
}
