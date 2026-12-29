import Foundation

/// Part of the sensor and size of the picture, as in the menus Sensor Mode and Resolution of the R5 C.
public enum SensorFrame: String, CaseIterable, Codable, Identifiable, Sendable {
    case full8K = "8K, full frame", full4K = "4K, full frame", full2K = "2K, full frame"
    case super35At6K = "5.9K, Super 35", super35At4K = "4K, Super 35", super35At2K = "2K, Super 35"
    case super16At3K = "2.9K, Super 16", super16At2K = "2K, Super 16"
    public var id: Self { self }
}

/// Slow & Fast Motion of the EOS R5 C, after the tables of its manual.
public enum SlowMotion {
    /// The fastest recording rate for each picture that a format offers. Empty if the manual lists none.
    public static func frames(for format: String) -> [(frame: SensorFrame, fastest: Int)] {
        if format.hasPrefix("RAW HQ") { return [(.super35At6K, 30), (.super16At3K, 120)] }
        if format.hasPrefix("RAW ST") { return [(.full8K, 30), (.super35At6K, 60), (.super16At3K, 120)] }
        if format.hasPrefix("RAW LT") { return [(.full8K, 60), (.super35At6K, 60), (.super16At3K, 120)] }
        if format.contains("HDMI") { return [] }
        let small: [(SensorFrame, Int)] = [(.full4K, 120), (.full2K, 120), (.super35At4K, 60), (.super35At2K, 120), (.super16At2K, 120)]
        // Only HEVC goes up to 8K, and there it is no faster than normal speed.
        return format.contains("HEVC") ? [(.full8K, 30)] + small : small
    }

    /// Rates that are faster than the clip plays, slowest first.
    public static func rates(for frameRate: String, format: String, frame: SensorFrame) -> [Int] {
        guard let fastest = frames(for: format).first(where: { $0.frame == frame })?.fastest else { return [] }
        let all: [Int] = switch frameRate {
        // 8K in MP4 ends at 24 here, so there is no slow motion.
        case "23.98", "24.00": format.hasPrefix("MP4") && frame == .full8K ? [] : [30, 48, 60, 72, 96, 120]
        case "25.00": [50, 60, 75, 100, 120]
        case "29.97": [48, 60, 90, 120]
        case "50.00": [60, 75, 100, 120]
        default: [90, 120]
        }
        return all.filter { $0 <= fastest }
    }

    /// The camera only focuses by itself at these rates.
    public static let ratesWithAutofocus: Set<Int> = [24, 25, 30, 48, 50, 60, 100, 120]
}
