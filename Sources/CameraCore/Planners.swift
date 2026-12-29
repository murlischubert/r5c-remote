import Foundation

/// From an event and a movie to an interval and back.
public struct TimeLapsePlan: Codable, Equatable, Sendable {
    /// How long the event takes that is photographed, in minutes.
    public var eventMinutes = 30.0
    /// How long the movie should be, in seconds.
    public var movieSeconds = 10.0
    public var framesPerSecond = 25
    /// Long exposures blur everything that moves, so the movie runs smoothly. Short ones look crisp and restless.
    public var isSmooth = false
    /// The light changes, as at sunset. The app then follows it with the exposure.
    public var followsLight = false

    public init(eventMinutes: Double = 30, movieSeconds: Double = 10, framesPerSecond: Int = 25) {
        self.eventMinutes = eventMinutes
        self.movieSeconds = movieSeconds
        self.framesPerSecond = framesPerSecond
    }

    /// Plans saved by earlier versions have fewer values.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ standard: Value) -> Value { (try? values.decodeIfPresent(Value.self, forKey: key)) ?? standard }
        (eventMinutes, movieSeconds, framesPerSecond) = (read(.eventMinutes, eventMinutes), read(.movieSeconds, movieSeconds), read(.framesPerSecond, framesPerSecond))
        (isSmooth, followsLight) = (read(.isSmooth, isSmooth), read(.followsLight, followsLight))
    }

    /// Photos for the whole movie, one for each frame.
    public var photos: Int { max(2, Int((min(3600, max(0, movieSeconds)) * Double(framesPerSecond)).rounded())) }

    /// Time from one photo to the next in seconds, in steps that are easy to read. Never longer than the event allows.
    public var interval: Double {
        let exact = min(525_600, max(0, eventMinutes)) * 60 / Double(max(1, photos - 1))
        let step = exact < 10 ? 0.1 : exact < 60 ? 0.5 : 1
        // Dividing steps of a tenth leaves rounding errors behind, which nobody wants to read.
        return max(0.1, ((exact / step + 1e-9).rounded(.down) * step * 10).rounded() / 10)
    }

    /// How many times faster than life.
    public var speedUp: Double { interval * Double(framesPerSecond) }

    /// The exposure at which motion looks natural, half of the interval. The camera also needs time to save the photo.
    public var naturalExposure: Double { interval / 2 }

    /// Seconds between two photos that the camera needs for itself, on top of the exposure.
    public static let savingSeconds = 1.0
    /// The longest exposure that leaves the camera enough time.
    public var longestExposure: Double { max(0.1, interval - Self.savingSeconds) }

    /// Whether the camera can keep up with this exposure.
    public func isPossible(exposure: Double) -> Bool { exposure + Self.savingSeconds <= interval }
}

/// The longest exposure at which stars stay points.
public enum StarRule {
    /// Distance between two pixels in micrometers. The sensor of the R5 C is 36 mm wide and has 8192 pixels in a row.
    public static let pixelPitchR5C = 36_000.0 / 8192

    /// The NPF rule by Frédéric Michaud for the Société Astronomique du Havre, in its short form.
    public static func seconds(focalLength: Double, aperture: Double, pixelPitch: Double = pixelPitchR5C) -> Double? {
        guard focalLength >= 1, aperture > 0, pixelPitch > 0 else { return nil }
        return (35 * aperture + 30 * pixelPitch) / focalLength
    }

    /// The slowest speed of the camera that is not longer than that.
    public static func speed(focalLength: Double, aperture: Double, choices: [String]) -> String? {
        guard let limit = seconds(focalLength: focalLength, aperture: aperture) else { return nil }
        return choices.compactMap { choice in ShutterSpeed.seconds(choice).map { (choice, $0) } }.filter { $0.1 <= limit * 1.02 }.max { $0.1 < $1.1 }?.0
    }

    /// The focal length in the name of a lens. Zooms count with their wide end, because that is what night skies are shot with.
    public static func focalLength(of lens: String) -> Double? {
        guard let match = lens.firstMatch(of: /(\d{1,3}(?:\.\d)?)(?:-\d{1,4}(?:\.\d)?)?\s?mm/) else { return nil }
        return Double(match.1)
    }
}

/// Depth of field close up, and how many photos a stack needs.
public struct MacroPlan: Codable, Equatable, Sendable {
    /// Size on the sensor divided by the real size: 1 is 1:1.
    public var magnification = 0.5
    /// Depth of the subject in millimeters.
    public var depth = 20.0

    public init(magnification: Double = 0.5, depth: Double = 20) {
        self.magnification = magnification
        self.depth = depth
    }

    /// Two pixels of the R5 C. A stack is looked at closely, so the usual 0.03 mm would be too coarse.
    public static let circle = 2 * StarRule.pixelPitchR5C / 1000

    /// Depth that is sharp in one photo, in millimeters: 2·N·c·(m+1)/m². Lenses with inner focusing differ a little.
    public func depthOfField(aperture: Double) -> Double? {
        guard aperture > 0, magnification > 0 else { return nil }
        return 2 * aperture * Self.circle * (magnification + 1) / (magnification * magnification)
    }

    /// Photos for the whole subject, each overlapping the next by a third.
    public func photos(aperture: Double) -> Int? {
        guard let sharp = depthOfField(aperture: aperture), sharp > 0, depth > 0 else { return nil }
        return max(2, Int(min(499, (depth / (sharp * 2 / 3)).rounded(.up))) + 1)
    }

    /// The aperture on the lens at which fine detail is still sharp at this scale. Close up, the lens works like one with a smaller opening.
    public var bestApertures: ClosedRange<Double> {
        switch magnification {
        case ..<0.3: 5.6...8
        case ..<0.75: 5.6...6.3
        case ..<1.2: 4...5.6
        default: 2.8...4
        }
    }

    /// The aperture that counts, because a lens that is moved out for close-ups gets darker and bends the light more.
    public func effectiveAperture(_ aperture: Double) -> Double { aperture * (1 + magnification) }
}

/// Dark filters in front of the lens, by their usual names. The number says how much less light comes through.
public enum NDFilter: Int, CaseIterable, Codable, Identifiable, Sendable {
    case none = 1, nd8 = 8, nd64 = 64, nd1000 = 1000
    public var id: Self { self }
    public var name: String { self == .none ? "None" : "ND\(rawValue)" }

    /// The exposure with the filter, from the one without.
    public func seconds(without filter: Double) -> Double { filter * Double(rawValue) }
}
