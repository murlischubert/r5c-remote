import CameraCore
import Foundation
import Observation

/// What is set on the camera body for this shoot. Browser Remote can neither read nor change these values,
/// so the app asks for them once and uses them for its checks, for false colour and in the camera report.
struct ShootProject: Codable, Equatable {
    enum Light: String, CaseIterable, Codable, Identifiable {
        case steady = "Flicker-free", mains50 = "50 Hz mains", mains60 = "60 Hz mains"
        var id: Self { self }
    }

    static let frameRates = ["23.98", "24.00", "25.00", "29.97", "50.00", "59.94"]
    /// Main Rec Format, as in the menu of the camera. The first four are RAW.
    static let formats = ["RAW HQ", "RAW ST", "RAW LT", "HDMI RAW", "XF-AVC YCC422 10 bit", "MP4(HEVC) YCC422 10 bit", "MP4(HEVC) YCC420 10 bit", "MP4(H.264) YCC420 8 bit"]

    var production = ""
    var camera = "A"
    var frameRate = "25.00"
    var format = "XF-AVC YCC422 10 bit"
    var curve = SignalCurve.canonLog3
    var light = Light.steady
    var usesHighBase = false
    var kelvin = 5600
    /// Steps done on the camera body.
    var done: Set<BodyStep> = []

    var framesPerSecond: Double {
        switch frameRate {
        case "23.98": 24000.0 / 1001
        case "29.97": 30000.0 / 1001
        case "59.94": 60000.0 / 1001
        default: Double(frameRate) ?? 25
        }
    }

    /// RAW is always recorded with the base values of Canon Log 3.
    var sensorCurve: SignalCurve { format.contains("RAW") ? .canonLog3 : curve }

    var baseISO: Int {
        let base = CinemaValues.baseISO(sensorCurve)
        return usesHighBase ? base.high : base.low
    }

    /// 180° is the standard for natural motion. Under lamps that flicker with the mains, the exposure has to cover
    /// whole flashes, so the nearest angle for that is used, for example 172.8° with 24 frames and 50 Hz.
    var shutterAngle: Double {
        let flashes: Double
        switch light {
        case .steady: return 180
        case .mains50: flashes = 100
        case .mains60: flashes = 120
        }
        let perFlash = 360 * framesPerSecond / flashes
        let candidates = (1...12).map { Double($0) * perFlash }.filter { $0 <= 360 }
        // Of two similar angles the smaller one is sharper.
        return candidates.min { abs($0 - 180) + ($0 > 180 ? 2 : 0) < abs($1 - 180) + ($1 > 180 ? 2 : 0) } ?? 180
    }
}

/// Settings that only exist in the menus of the camera. Names as in Canon's English manual.
enum BodyStep: String, CaseIterable, Codable, Identifiable {
    case format, picture, power, timecode, metadata, hdmi, audio
    var id: Self { self }

    var title: String {
        switch self {
        case .format: "Frame rate and format"
        case .picture: "Custom picture"
        case .power: "Power"
        case .timecode: "Timecode"
        case .metadata: "Clip names"
        case .hdmi: "HDMI for measuring"
        case .audio: "Audio"
        }
    }

    func text(_ project: ShootProject) -> String {
        switch self {
        case .format:
            let system = project.frameRate == "24.00" ? "24.00 Hz" : ["25.00", "50.00"].contains(project.frameRate) ? "50.00 Hz" : "59.94 Hz"
            return "Recording/Media Setup: System Frequency \(system) (the camera restarts), Frame Rate \(project.frameRate)P, Main Rec Format \(project.format)."
        case .picture: return project.curve == .canonLog3 ? "Custom Picture: choose file C2, Canon Log 3 / C.Gamut." : "Custom Picture: choose file C1, BT.709 Wide DR."
        case .power: return "System Setup: Power Saving Mode Off, otherwise the network is blocked. Use mains power or an LP-E6P for high frame rates in 8K."
        case .timecode: return "System Setup: Time Code Run, Rec Run for one camera, Free Run with several cameras or external sound."
        case .metadata: return "Recording/Media Setup › Metadata: Camera Index \(project.camera), Reel Number."
        case .hdmi: return "Monitoring Setup: OSD Output: HDMI Off, View Assist: HDMI Off, Range: HDMI Narrow Range. Otherwise the scopes measure a changed picture."
        case .audio: return "Audio Setup: level set to Manual, peaks only now and then above -18 dB on the meter."
        }
    }
}

/// One recording in the camera, as noted on a camera report.
struct Take: Codable, Equatable, Identifiable {
    var id = UUID()
    var scene: String
    var number: Int
    let start: Date
    var end: Date?
    var startTimecode: String?
    var endTimecode: String?
    /// Camera values at the start, for example “ISO 800 · 180° · f/4.0 · 5600 K”.
    var exposure: String
    /// The project at that time, because it may change later.
    var production = "", camera = "", frameRate = "", format = "", gamma = ""
    /// Over, but nobody saw when it ended.
    var isClosed = false
    var isGood = false
    var note = ""

    var duration: TimeInterval? { end.map { $0.timeIntervalSince(start) } }

    /// Whether a recording seen now is still this one, although the connection was gone for a while.
    /// Timecode and clock must have advanced by the same time. Without timecode the benefit of the doubt applies.
    func continues(at date: Date, timecode: String?) -> Bool {
        guard end == nil, !isClosed, date.timeIntervalSince(start) < 6 * 3600 else { return false }
        guard let first = startTimecode.flatMap(Self.seconds), let now = timecode.flatMap(Self.seconds) else { return true }
        let difference = (now - first - date.timeIntervalSince(start)).truncatingRemainder(dividingBy: 86400)
        return min(abs(difference), 86400 - abs(difference)) < 3
    }

    private static func seconds(_ timecode: String) -> Double? {
        let parts = timecode.split { ":;.".contains($0) }.compactMap { Double($0) }
        return parts.count >= 3 ? parts[0] * 3600 + parts[1] * 60 + parts[2] : nil
    }
}

/// Slate and list of takes. Every recording is added by itself, also if it was started on the camera.
@MainActor
@Observable
final class TakeLog {
    var scene: String {
        didSet {
            defaults.set(scene, forKey: "scene")
            // Continues the count of a scene that already has takes, also after correcting a typing error.
            if scene != oldValue { next = (takes.filter { $0.scene == scene }.map(\.number).max() ?? 0) + 1 }
        }
    }
    /// Number of the next take.
    var next: Int { didSet { defaults.set(next, forKey: "nextTake") } }
    /// Newest first.
    private(set) var takes: [Take] { didSet { defaults.set(try? JSONEncoder().encode(takes), forKey: "takes") } }
    @ObservationIgnored private let defaults: UserDefaults
    private static let limit = 5000

    init(defaults: UserDefaults) {
        self.defaults = defaults
        scene = defaults.string(forKey: "scene") ?? "1"
        next = max(1, defaults.integer(forKey: "nextTake"))
        takes = defaults.data(forKey: "takes").flatMap { try? JSONDecoder().decode([Take].self, from: $0) } ?? []
    }

    func begin(_ project: ShootProject, timecode: String?, exposure: String, at date: Date = Date()) {
        // Still the same clip, for example after the network was gone for a moment.
        if let last = takes.first, last.continues(at: date, timecode: timecode) { return }
        takes.insert(Take(scene: scene, number: next, start: date, startTimecode: timecode, exposure: exposure, production: project.production, camera: project.camera,
                          frameRate: project.frameRate, format: project.format, gamma: project.curve.rawValue), at: 0)
        if takes.count > Self.limit { takes.removeLast() }
        next += 1
    }

    /// If the end was not seen, because the connection was gone, the take stays without an end instead of getting a wrong one.
    func end(timecode: String?, isSeen: Bool = true, at date: Date = Date()) {
        guard let first = takes.first, first.end == nil, !first.isClosed else { return }
        if isSeen {
            takes[0].end = date
            takes[0].endTimecode = timecode
        } else {
            takes[0].isClosed = true
        }
    }

    func update(_ take: Take) {
        if let index = takes.firstIndex(where: { $0.id == take.id }) { takes[index] = take }
    }

    func removeAll() {
        takes = []
        next = 1
    }

    /// Camera report as a table for spreadsheets and editing software, oldest take first.
    func report() -> String {
        func field(_ text: String) -> String {
            // A leading sign would be read as a formula by spreadsheets.
            let safe = text.first.map { "=+-@".contains($0) } == true ? "'" + text : text
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day(), time = Date.ISO8601FormatStyle(timeZone: .current).time(includingFractionalSeconds: false)
        let head = ["Production", "Camera", "Date", "Time", "Scene", "Take", "Good", "TC In", "TC Out", "Seconds", "Exposure", "Frame rate", "Format", "Gamma", "Note"]
        let rows = takes.reversed().map { take in
            [take.production, take.camera, take.start.formatted(day), take.start.formatted(time), take.scene, String(take.number), take.isGood ? "yes" : "",
             take.startTimecode ?? "", take.endTimecode ?? "", take.duration.map { String(Int($0.rounded())) } ?? "", take.exposure, take.frameRate, take.format, take.gamma, take.note]
        }
        return ([head] + rows).map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}
