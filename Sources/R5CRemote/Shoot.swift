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

    /// Gamma and color space, as in the menu Custom Picture › Gamma/Color Space of the R5 C.
    struct Picture: Hashable, Identifiable {
        let curve: SignalCurve
        let space: SignalSpace
        var id: Self { self }
        var name: String { "\(curve == .rec709 ? "BT.709 Standard" : curve.rawValue) / \(space.rawValue)" }
        /// For signals that do not have to come from this menu, such as the live view in PHOTO.
        var signalName: String { curve == .rec709 ? "Rec.709" : name }
    }

    static let pictures = [Picture(curve: .canonLog3, space: .cinemaGamut), Picture(curve: .canonLog3, space: .bt2020), Picture(curve: .canonLog3, space: .bt709), Picture(curve: .pq, space: .bt2020),
                           Picture(curve: .hlg, space: .bt2020), Picture(curve: .wideDR, space: .bt709), Picture(curve: .wideDR, space: .bt2020), Picture(curve: .rec709, space: .bt709)]

    var production = ""
    var camera = "A"
    var frameRate = "25.00"
    /// Frames per second in Slow & Fast Motion, `nil` for normal speed.
    var captureRate: Int?
    /// Slow or fast motion was chosen, but format and picture have no speed for it. Kept, so that the reason and the way out can be shown.
    var blocked: Pace?
    /// One of the other special modes of the camera. They cannot be combined with each other or with Slow & Fast Motion.
    var special: RecordingMode?
    /// Interval Rec: Time Interval, in seconds.
    var interval = 5
    /// Frames that interval and frame recording take at a time.
    var frameCount = 1
    /// How long the thing lasts that becomes a short clip, for an interval and for a slow frame rate, and how long the clip should be.
    var eventMinutes = 30.0, fastMinutes = 2.0, clipSeconds = 10.0
    var format = "XF-AVC YCC422 10 bit"
    /// Only needed for Slow & Fast Motion, because it decides about the fastest speed.
    var frame = SensorFrame.full4K
    var curve = SignalCurve.canonLog3
    var space = SignalSpace.cinemaGamut
    var light = Light.steady
    var usesHighBase = false
    var kelvin = 5600
    /// Steps done on the camera body.
    var done: Set<BodyStep> = []

    var picture: Picture {
        get { Picture(curve: curve, space: space) }
        set { (curve, space) = (newValue.curve, newValue.space) }
    }

    /// Frames per second that the shutter has to do with. In Slow & Fast Motion the sensor runs at another speed than the movie.
    var sensorRate: Double { captureRate.map(Double.init) ?? framesPerSecond }

    /// Speeds that the R5 C offers with this frame rate, format and picture, without the normal one.
    var captureRates: [Int] { SlowMotion.rates(for: frameRate, format: format, frame: frame) }
    var slowRates: [Int] { captureRates.filter { Double($0) > framesPerSecond } }
    var fastRates: [Int] { captureRates.filter { Double($0) < framesPerSecond } }

    /// Keeps the choice of a speed possible after another frame rate, format or picture was chosen. Slow motion stays slow, and fast motion fast.
    mutating func fitCaptureRate(isFast: Bool? = nil) {
        let frames = SlowMotion.frames(for: format).map(\.frame)
        if !frames.isEmpty, !frames.contains(frame) { frame = frames.first { $0 == .full4K || $0 == .super35At6K } ?? frames[0] }
        guard recordingMode == .slowFast else { return }
        let wantsFast = blocked.map { $0 == .fast } ?? isFast ?? (sensorRate < framesPerSecond), side = wantsFast ? fastRates : slowRates
        if let current = captureRate { if !side.contains(current) { captureRate = side.min { abs($0 - current) < abs($1 - current) } } } else { captureRate = usualRate(wantsFast ? .fast : .slow) }
        blocked = captureRate == nil ? (wantsFast ? .fast : .slow) : nil
    }

    /// The speed to begin with, `nil` if there is none.
    private func usualRate(_ pace: Pace?) -> Int? {
        switch pace {
        case .slow: slowRates.last { $0 <= 100 } ?? slowRates.last
        case .fast: lapse(for: .fast).rate(from: captureRates)
        default: nil
        }
    }

    /// How much slower the clip plays, for example 4 for a hundred frames at 25p. Below 1 it plays faster.
    var slowdown: Double { sensorRate / framesPerSecond }

    // MARK: Special modes

    /// What time should do in the clip.
    enum Pace: String, CaseIterable, Codable, Identifiable {
        case slow = "Slow motion", fast = "Fast motion", interval = "Interval", frame = "Frame by frame", pre = "Pre-recording", continuous = "Continuous"
        var id: Self { self }

        var promise: String {
            switch self {
            case .slow: "Every detail of a fast moment"
            case .fast: "Minutes in seconds: clouds, traffic, people"
            case .interval: "Hours in seconds: a sunset, a flower, a building site"
            case .frame: "Animation: a few frames each time you press"
            case .pre: "The 3 seconds before you pressed, too"
            case .continuous: "Takes on card 1, and card 2 never stops"
            }
        }

        var symbol: String {
            switch self {
            case .slow: "tortoise"
            case .fast: "hare"
            case .interval: "timer"
            case .frame: "square.stack.3d.forward.dottedline"
            case .pre: "gobackward"
            case .continuous: "infinity"
            }
        }
    }

    var recordingMode: RecordingMode { captureRate != nil || blocked != nil ? .slowFast : special ?? .normal }

    /// `nil` for normal recording.
    var pace: Pace? {
        switch recordingMode {
        case .normal: nil
        case .slowFast: blocked ?? (slowdown < 1 ? .fast : .slow)
        case .preRecording: .pre
        case .frame: .frame
        case .interval: .interval
        case .continuous: .continuous
        }
    }

    mutating func choose(_ pace: Pace?) {
        guard pace != self.pace else { return }
        special = switch pace {
        case nil, .slow, .fast: nil
        case .interval: .interval
        case .frame: .frame
        case .pre: .preRecording
        case .continuous: .continuous
        }
        captureRate = usualRate(pace)
        blocked = captureRate == nil && (pace == .slow || pace == .fast) ? pace : nil
        if pace == .interval { interval = lapse(for: .interval).interval(count: frameCount) }
    }

    mutating func choose(_ mode: RecordingMode) {
        switch mode {
        // Some modes have the same name as their pace, so the type has to be there.
        case .normal: choose(Pace?.none)
        case .slowFast: if recordingMode != .slowFast { choose(Pace.slow) }
        case .preRecording: choose(Pace.pre)
        case .frame: choose(Pace.frame)
        case .interval: choose(Pace.interval)
        case .continuous: choose(Pace.continuous)
        }
    }

    /// From the length of the event to the length of the clip.
    func lapse(for pace: Pace) -> ClipLapse { ClipLapse(eventSeconds: (pace == .fast ? fastMinutes : eventMinutes) * 60, clipSeconds: clipSeconds, framesPerSecond: framesPerSecond) }

    /// Works out the speed or the interval again, after the length of the event or of the clip was changed.
    mutating func followLapse() {
        if pace == .fast { captureRate = lapse(for: .fast).rate(from: captureRates) ?? captureRate }
        if pace == .interval { interval = lapse(for: .interval).interval(count: frameCount) }
    }

    /// How many seconds of the clip one second of life becomes. `nil` if the clip only grows when somebody presses.
    var clipPace: Double? {
        switch recordingMode {
        case .slowFast: slowdown
        case .interval: Double(frameCount) / Double(max(1, interval)) / framesPerSecond
        case .frame: nil
        case .normal, .preRecording, .continuous: 1
        }
    }

    /// Presses for a clip of the planned length, in frame recording.
    var presses: Int { Int((min(86_400, max(0, clipSeconds.isFinite ? clipSeconds : 0)) * framesPerSecond / Double(max(1, frameCount))).rounded(.up)) }

    /// Why the camera cannot do this with the chosen format.
    var modeProblem: String? {
        switch recordingMode {
        case .preRecording where format.contains("RAW"): "Pre-Recording does not work with RAW. Choose XF-AVC or MP4."
        case .continuous where !format.hasPrefix("MP4"): "Continuous recording only works with MP4 as the main format."
        default: nil
        }
    }

    /// For the bar at the top and the list of takes, for example “S&F 100 fps”.
    var modeLabel: String? {
        switch recordingMode {
        case .normal: nil
        case .slowFast: captureRate.map { "S&F \($0) fps" } ?? "S&F"
        case .preRecording: "PRE"
        case .frame: "FRM \(frameCount)"
        case .interval: "INT \(Self.text(interval))"
        case .continuous: "CONT"
        }
    }

    /// As in the menu of the camera, for example “5 sec” or “2 min”.
    static func text(_ interval: Int) -> String { interval < 60 ? "\(interval) sec" : "\(interval / 60) min" }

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
    var shutterAngle: Double { steadyAngle ?? 180 }

    /// Whether no angle covers whole flashes of the lamps, for example with 120 frames at 50 Hz.
    var flickersAtAnyAngle: Bool { steadyAngle == nil }

    private var steadyAngle: Double? {
        let flashes: Double
        switch light {
        case .steady: return 180
        case .mains50: flashes = 100
        case .mains60: flashes = 120
        }
        let perFlash = 360 * sensorRate / flashes
        // At slow rates an angle covers dozens of flashes.
        let candidates = (1...max(12, Int(360 / perFlash))).map { Double($0) * perFlash }.filter { $0 <= 360 }
        // Of two similar angles the smaller one is sharper.
        return candidates.min { abs($0 - 180) + ($0 > 180 ? 2 : 0) < abs($1 - 180) + ($1 > 180 ? 2 : 0) }
    }
}

extension ShootProject {
    /// Earlier versions saved fewer values. What they did save must not be lost because of that.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ standard: Value) -> Value { (try? values.decodeIfPresent(Value.self, forKey: key)) ?? standard }
        (production, camera, frameRate, format) = (read(.production, production), read(.camera, camera), read(.frameRate, frameRate), read(.format, format))
        captureRate = try? values.decodeIfPresent(Int.self, forKey: .captureRate)
        special = try? values.decodeIfPresent(RecordingMode.self, forKey: .special)
        blocked = try? values.decodeIfPresent(Pace.self, forKey: .blocked)
        (interval, frameCount) = (read(.interval, interval), read(.frameCount, frameCount))
        (eventMinutes, fastMinutes, clipSeconds) = (read(.eventMinutes, eventMinutes), read(.fastMinutes, fastMinutes), read(.clipSeconds, clipSeconds))
        frame = read(.frame, frame)
        curve = read(.curve, curve)
        // Before the color space could be chosen, the only picture for normal screens was BT.709 Wide DR.
        if curve == .rec709, !values.contains(.space) { curve = .wideDR }
        space = read(.space, curve == .canonLog3 ? .cinemaGamut : curve.isHDR ? .bt2020 : .bt709)
        (light, usesHighBase, kelvin, done) = (read(.light, light), read(.usesHighBase, usesHighBase), read(.kelvin, kelvin), read(.done, done))
    }
}

/// Settings that only exist in the menus of the camera. Names as in Canon's English manual.
enum BodyStep: String, CaseIterable, Codable, Identifiable {
    case format, speed, picture, power, relay, timecode, metadata, hdmi, audio
    var id: Self { self }

    var title: String {
        switch self {
        case .format: "Frame rate and format"
        case .speed: "Recording mode"
        case .relay: "Two cards"
        case .picture: "Custom picture"
        case .power: "Power"
        case .timecode: "Timecode"
        case .metadata: "Clip names"
        case .hdmi: "Clean HDMI"
        case .audio: "Audio"
        }
    }

    func text(_ project: ShootProject) -> String {
        switch self {
        case .format:
            let system = project.frameRate == "24.00" ? "24.00 Hz" : ["25.00", "50.00"].contains(project.frameRate) ? "50.00 Hz" : "59.94 Hz"
            let start = "Recording/Media Setup: System Frequency \(system) (the camera restarts), Frame Rate \(project.frameRate)P, Main Rec Format \(project.format)."
            return project.captureRate == nil ? start : start + " Sensor Mode and Resolution for \(project.frame.rawValue)."
        case .picture:
            // The files that the camera comes with. Others have to be set by hand.
            let file = ["Canon Log 3 / C.Gamut": "C2", "PQ / BT.2020": "C3", "HLG / BT.2020": "C4", "BT.709 Wide DR / BT.709": "C1", "BT.709 Standard / BT.709": "C5"][project.picture.name]
            return file.map { "Custom Picture: choose file \($0), \(project.picture.name)." } ?? "Custom Picture: edit a free file and set Gamma/Color Space to \(project.picture.name)."
        case .speed:
            let start = "Recording/Media Setup › Recording Mode: \(project.recordingMode.rawValue)"
            return switch project.recordingMode {
            case .normal: start + "."
            case .slowFast: start + (project.captureRate.map { ", Slow & Fast Frame Rate: \($0)." } ?? ", which has no \(project.pace == .fast ? "fast" : "slow") speed with this format and picture.") + " The clip has no sound. S&F Clip/Audio (WAV) records it as a separate file for up to 60 minutes, on an SD card in the slot without video. Use a CFexpress card for the video, or an SD card with the mark V90."
            case .preRecording: start + ". The camera shows PRE STBY and always keeps the last 3 seconds, with sound."
            case .frame: start + ", Frame Rec: Frame Rate: \(project.frameCount), which is the number of frames at a press. When the animation is finished, choose Normal Recording: only then does the camera join all frames to one clip."
            case .interval: start + ", Interval Rec: Time Interval: \(ShootProject.text(project.interval)), Interval Rec: Frame Rate: \(project.frameCount), which is the number of frames each time."
            case .continuous: start + ", with a card in both slots. Continuous Recording: REC starts card 2, and STBY ends both cards."
            }
        case .relay:
            if [.slowFast, .continuous].contains(project.recordingMode) { return "Recording/Media Setup › 2nd Card Rec Functions: Off. Relay and Double Slot Recording do not work together with \(project.recordingMode.rawValue)." }
            guard !project.format.contains("RAW") else {
                return "Recording/Media Setup › 2nd Card Rec Functions: Double Slot Recording writes the same clip on both cards and ends when the first one is full. Relay Recording does not work with RAW. SD cards above 650 Mbps cannot do either."
            }
            return "Recording/Media Setup › 2nd Card Rec Functions. Relay Recording: goes on with a second clip when one card is full. Double Slot Recording: the same clip on both cards, ends when the first one is full. SD cards above 650 Mbps cannot do either."
        case .power: return "System Setup: Power Saving Mode Off, otherwise the network is blocked. For long recordings, use mains power (PD-E2 or DR-E6C); 8K at high frame rates needs it, or an LP-E6P."
        case .timecode where [.slowFast, .frame, .interval].contains(project.recordingMode): return "The camera counts in Rec Run by itself in this mode, and sends no timecode over HDMI or its socket."
        case .timecode where project.recordingMode == .preRecording: return "The camera counts in Free Run by itself in this mode. The timecode of a clip begins 3 seconds before you press."
        case .timecode: return "System Setup: Time Code Mode Preset, then Time Code Run: Rec Run for one camera, Free Run with several cameras or external sound."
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
    /// Special mode, for example “S&F 100 fps”. Missing in takes from before version 1.0.
    var mode: String?
    /// How often somebody has pressed in frame recording, where all frames become one clip.
    var presses: Int?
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

    /// The clip of frame recording that is still growing.
    var animation: Take? { takes.first.flatMap { $0.presses != nil && $0.end == nil && !$0.isClosed ? $0 : nil } }

    /// `isFrame`: the camera takes a few frames and stops by itself. All of them belong to one clip until its mode is changed.
    func begin(_ project: ShootProject, timecode: String?, exposure: String, isFrame: Bool = false, at date: Date = Date()) {
        if isFrame, let growing = animation { return takes[0].presses = (growing.presses ?? 0) + 1 }
        // Still the same clip, for example after the network was gone for a moment.
        if let last = takes.first, last.continues(at: date, timecode: timecode) { return }
        takes.insert(Take(scene: scene, number: next, start: date, startTimecode: timecode, exposure: exposure, production: project.production, camera: project.camera,
                          frameRate: project.frameRate, format: project.format, gamma: project.picture.name, mode: project.modeLabel, presses: isFrame ? 1 : nil), at: 0)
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
        let head = ["Production", "Camera", "Date", "Time", "Scene", "Take", "Good", "TC In", "TC Out", "Seconds", "Exposure", "Frame rate", "Format", "Gamma", "Note", "Recording mode"]
        let rows = takes.reversed().map { take in
            [take.production, take.camera, take.start.formatted(day), take.start.formatted(time), take.scene, String(take.number), take.isGood ? "yes" : "",
             take.startTimecode ?? "", take.endTimecode ?? "", take.duration.map { String(Int($0.rounded())) } ?? "", take.exposure, take.frameRate, take.format, take.gamma, take.note, take.mode ?? ""]
        }
        return ([head] + rows).map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}
