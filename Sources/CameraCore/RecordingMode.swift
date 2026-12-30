import Foundation

/// Recording Mode in the menu Recording/Media Setup of the R5 C, with its names from Canon's English manual.
public enum RecordingMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case normal = "Normal Recording"
    case slowFast = "Slow & Fast Motion"
    case preRecording = "Pre-Recording"
    case frame = "Frame Recording"
    case interval = "Interval Recording"
    case continuous = "Main / Continuous Rec"
    public var id: Self { self }

    /// What the camera shows in front of STBY and REC. Continuous recording has its own mark next to the second card.
    public var mark: String? {
        switch self {
        case .slowFast: "S&F"
        case .preRecording: "PRE"
        case .frame: "FRM"
        case .interval: "INT"
        case .normal, .continuous: nil
        }
    }

    /// The mode in a status such as “S&F STBY”. Without a mark it is normal or continuous recording. `nil` for words that say nothing about it.
    public static func reported(_ text: String) -> RecordingMode? {
        let text = text.uppercased()
        if let marked = allCases.first(where: { $0.mark.map(text.hasPrefix) ?? false }) { return marked }
        return ["REC", "STBY"].contains(text) ? .normal : nil
    }

    /// Whether the camera can be in this mode when it reports `mode`.
    public func fits(_ mode: RecordingMode) -> Bool { mode == self || self == .continuous && mode == .normal }

    public var hasSound: Bool { [.normal, .preRecording, .continuous].contains(self) }
}

/// A time-lapse that the camera makes by itself in VIDEO (Cinema), as a finished clip: with a slow frame rate or with an interval.
public struct ClipLapse: Equatable, Sendable {
    /// Interval Rec: Time Interval, in seconds.
    public static let intervals = [1, 2, 3, 5, 10, 15, 30, 60, 120, 180, 300, 600]
    /// Frames at a time, for interval and frame recording.
    public static let counts = [1, 3, 6, 9]

    public var eventSeconds: Double
    public var clipSeconds: Double
    /// Pictures per second of the finished clip.
    public var framesPerSecond: Double

    public init(eventSeconds: Double, clipSeconds: Double, framesPerSecond: Double) {
        self.eventSeconds = max(1, eventSeconds.isFinite ? eventSeconds : 1)
        self.clipSeconds = max(0.1, clipSeconds.isFinite ? clipSeconds : 1)
        self.framesPerSecond = max(1, framesPerSecond)
    }

    /// Pictures per second that would fit exactly.
    public var idealRate: Double { clipSeconds * framesPerSecond / eventSeconds }

    /// Below this, the slowest rate of the camera is still too fast, and only an interval gets there.
    public var needsInterval: Bool { idealRate < 0.75 }

    /// The rate that comes closest, only from those that make the clip faster than life.
    public func rate(from rates: [Int]) -> Int? { Self.nearest(idealRate, rates.filter { Double($0) < framesPerSecond - 0.5 }) }

    public func interval(count: Int) -> Int { Self.nearest(Double(max(1, count)) / idealRate, Self.intervals) ?? 1 }

    private static func nearest(_ goal: Double, _ list: [Int]) -> Int? { list.min { abs(log2(Double($0) / goal)) < abs(log2(Double($1) / goal)) } }
}
