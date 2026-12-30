import Foundation

/// Part of the sensor and size of the picture, as in the menus Sensor Mode and Resolution of the R5 C.
public enum SensorFrame: String, CaseIterable, Codable, Identifiable, Sendable {
    case full8K = "8K, full frame", full4K = "4K, full frame", full2K = "2K, full frame"
    case super35At6K = "5.9K, Super 35", super35At4K = "4K, Super 35", super35At2K = "2K, Super 35"
    case super16At3K = "2.9K, Super 16", super16At2K = "2K, Super 16"
    public var id: Self { self }
}

/// Slow & Fast Motion of the EOS R5 C, after the tables of its manual. The rates in between are there too.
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

    /// Every rate of the camera that is not the normal speed, slowest first. Slower ones than the clip plays make fast motion.
    public static func rates(for frameRate: String, format: String, frame: SensorFrame) -> [Int] {
        guard let fastest = frames(for: format).first(where: { $0.frame == frame })?.fastest else { return [] }
        let isFast = ["50.00", "59.94"].contains(frameRate)
        // RAW HQ, 8K in RAW ST and 8K in MP4 have no clips with 50 or 60 pictures per second.
        if isFast, fastest == 30, frame != .super16At3K { return [] }
        let all: [Int] = switch frameRate {
        case "23.98", "24.00": [1, 2, 3, 6, 12, 16, 18, 20, 22, 26, 28, 30, 32, 36, 40, 44, 48, 52, 56, 60, 72, 96, 120]
        case "25.00": [1, 5, 15, 17, 19, 21, 23, 26, 28, 30, 34, 38, 42, 46, 50, 54, 58, 60, 75, 100, 120]
        case "29.97": [1, 2, 3, 6, 15, 22, 24, 26, 28, 32, 36, 40, 44, 48, 52, 56, 60, 90, 120]
        case "50.00": [1, 5, 15, 25, 34, 38, 42, 46, 54, 58, 60, 75, 100, 120]
        default: [1, 2, 3, 6, 15, 30, 44, 48, 52, 56, 90, 120]
        }
        // 8K in MP4 is never faster than the clip plays, only slower.
        let limit = format.hasPrefix("MP4") && frame == .full8K ? min(fastest, frameRate == "29.97" ? 30 : frameRate == "25.00" ? 25 : 24) : fastest
        return all.filter { $0 <= limit }
    }

    /// The camera only focuses by itself at these rates.
    public static let ratesWithAutofocus: Set<Int> = [24, 25, 30, 48, 50, 60, 100, 120]
}
