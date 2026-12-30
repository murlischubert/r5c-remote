import Foundation

/// Follows the light of a sunset or a sunrise during a time-lapse, a third of a stop at a time: first with the shutter speed, then with the ISO.
/// The aperture stays, because it would change the depth of field.
public struct ExposureRamp: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public let key: SettingKey
        public let value: String

        public init(key: SettingKey, value: String) { (self.key, self.value) = (key, value) }
    }

    /// The longest exposure in seconds that still fits into the interval.
    public let longest: Double
    public let highestISO: Double
    /// How far the brightness may drift, in stops, before the exposure follows.
    public static let tolerance = 0.3
    /// One photo with a car or a bird in it must not change anything.
    private static let window = 5

    /// A night should not look like a day, so the picture follows a part of what the light does.
    private static let share = 0.15

    private var reference: Double?
    private var firstScene = 0.0
    /// Brightness of the last photos without their exposure, so that photos from before a change still count.
    private var scene: [Double] = []

    public init(longest: Double, highestISO: Double = 3200) {
        self.longest = longest
        self.highestISO = highestISO
    }

    /// Light that an exposure lets in, in stops.
    public static func stops(seconds: Double, iso: Double) -> Double { log2(max(1e-6, seconds) * max(1, iso) / 100) }

    /// `brightness` is that of the latest photo in stops, `taken` the exposure it was taken with, from `stops(seconds:iso:)`.
    /// Returns what to set for the next photo, `nil` if nothing has to change or nothing is left to change.
    public mutating func next(brightness: Double, taken: Double, settings: [CameraSetting]) -> Change? {
        guard brightness.isFinite, taken.isFinite else { return nil }
        scene = (scene + [brightness - taken]).suffix(Self.window)
        guard let reference else {
            self.reference = brightness
            firstScene = brightness - taken
            return nil
        }
        guard let shutter = settings.first(where: { $0.key == .shutterSpeed }), let iso = settings.first(where: { $0.key == .iso }),
              let seconds = ShutterSpeed.seconds(shutter.value), let sensitivity = Double(iso.value), scene.count >= 3 else { return nil }
        let now = scene.sorted()[scene.count / 2], expected = now + Self.stops(seconds: seconds, iso: sensitivity)
        let wanted = reference + min(1.5, max(-1.5, Self.share * (now - firstScene)))
        let missing = wanted - expected
        guard abs(missing) > Self.tolerance else { return nil }
        // Cameras can be set to whole steps. One that goes further than what is missing would have to be taken back at once, and the movie would flicker.
        func helps(_ step: Double) -> Bool { abs(missing - step) < abs(missing) - 0.05 }
        // The other value only takes over when this one has reached its end, and not while its next step is still too large.
        if missing > 0 {
            let canOpenLonger = !shutter.isReadOnly && shutter.choices.contains { ShutterSpeed.seconds($0).map { $0 > seconds * 1.05 && $0 <= longest * 1.02 } ?? false }
            return Self.neighbor(of: seconds, in: shutter, ShutterSpeed.seconds) { $0 > seconds * 1.05 && $0 <= longest * 1.02 && helps(log2($0 / seconds)) }
                ?? Self.neighbor(of: sensitivity, in: iso, Double.init) { !canOpenLonger && $0 > sensitivity && $0 <= highestISO && helps(log2($0 / sensitivity)) }
        }
        // The way back is the other way round: noise first.
        return Self.neighbor(of: sensitivity, in: iso, Double.init) { $0 < sensitivity && $0 >= 100 && helps(log2($0 / sensitivity)) }
            ?? Self.neighbor(of: seconds, in: shutter, ShutterSpeed.seconds) { $0 < seconds * 0.95 && (iso.isReadOnly || sensitivity <= 100 || !iso.choices.contains { Double($0).map { $0 < sensitivity && $0 >= 100 } ?? false }) && helps(log2($0 / seconds)) }
    }

    /// The nearest value that fits. Never more than one step, so that the movie has no jumps.
    private static func neighbor(of current: Double, in setting: CameraSetting, _ number: (String) -> Double?, where fits: (Double) -> Bool) -> Change? {
        guard !setting.isReadOnly else { return nil }
        return setting.choices.compactMap { text in number(text).map { (text, $0) } }.filter { fits($0.1) }.min { abs(log2($0.1 / current)) < abs(log2($1.1 / current)) }
            .map { Change(key: setting.key, value: $0.0) }
    }
}

/// How well the light uses the range of the sensor, read from a histogram of 256 levels.
public struct ExposureReading: Equatable, Sendable {
    /// Share of the picture at the upper end.
    public let clipped: Double
    /// Stops between the brightest detail and the upper end. Zero if something is clipped.
    public let headroom: Double

    public init?(histogram: [UInt32], curve: SignalCurve) {
        let total = histogram.reduce(0) { $0 + Double($1) }
        guard histogram.count == 256, total > 0 else { return nil }
        clipped = Double(histogram.suffix(3).reduce(0, +)) / total
        // A few bright pixels, such as a lamp far away, may clip.
        var rest = total * 0.005, level = 255
        while level > 0, rest > Double(histogram[level]) { rest -= Double(histogram[level]); level -= 1 }
        let brightest = curve.light(ofLevel: Double(level) / 255), end = curve.light(ofLevel: 0.97)
        headroom = brightest > 0 ? max(0, log2(end / brightest)) : 0
    }

    /// By how many thirds of a stop the exposure should change, `nil` if it is fine. How much is missing above the end of the signal cannot be seen, so that goes step by step.
    public var thirds: Int? {
        if clipped > 0.05 { return -6 }
        if clipped > 0.005 { return -3 }
        // Half a stop of room is a good reserve.
        let missing = Int(((headroom - 0.5) * 3).rounded(.down))
        return missing >= 2 ? min(missing, 9) : nil
    }
}
