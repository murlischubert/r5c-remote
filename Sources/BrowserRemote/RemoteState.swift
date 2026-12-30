import CameraCore
import Foundation

/// Everything the camera has reported, with one view on it for the known variants of the interface:
/// flat names as in the C100 Mark II (“Ossv”), and nested ones as in the XF series (“Oshutterinfo.Ovalue”).
struct RemoteState {
    private(set) var tree = JSONValue.object([:])
    /// Lists of allowed values, by the name used with `getprop`.
    var choices: [String: [String]] = [:]

    mutating func merge(_ answer: JSONValue) {
        tree.merge(answer)
    }

    /// One setting of the camera's web page.
    struct Control {
        let key: SettingKey
        let label: String
        let group: String
        /// Where the value is found, the first match counts.
        let paths: [String]
        /// Name in `getprop` and `setprop`.
        var properties: [String] = []
        /// `drivelens` parameter that takes “plus” and “minus”.
        var step: String?
        var names: [String: String]?
        /// Values to offer if the camera does not list them. Only for modes; the answer of the camera decides.
        var usual: [String] = []
    }

    static let controls: [Control] = [
        Control(key: .iso, label: "ISO / Gain", group: "Exposure", paths: ["Ogcv", "Oisogaininfo.Ovalue", "Oisogain.Ovalue"], properties: ["gcv"], step: "gain"),
        Control(key: .baseISO, label: "Base ISO", group: "Exposure", paths: ["Obaseiso", "Obaseisoinfo", "Obiso", "Oisogaininfo.Obaseiso", "Oisogaininfo.Obase"], properties: ["baseiso", "biso"]),
        Control(key: .isoMode, label: "ISO mode", group: "Exposure", paths: ["Ogcm", "Oisogaininfo.Omode", "Oisogain.Omode"], properties: ["gcm"],
                names: ["iso": "ISO", "gain": "Gain", "manualgain": "Gain", "autogain": "Auto gain", "autoiso": "Auto ISO", "manual": "Manual", "auto": "Auto"]),
        Control(key: .shutterSpeed, label: "Shutter", group: "Exposure", paths: ["Ossv", "Oshutterinfo.Ovalue", "Oshutter.Ovalue"], properties: ["ssv"], step: "shutter"),
        Control(key: .shutterMode, label: "Shutter mode", group: "Exposure", paths: ["Ossm", "Oshutterinfo.Omode", "Oshutter.Omode"], properties: ["ssm"],
                names: ["angle": "Angle", "speed": "Speed", "cls": "Clear Scan", "clear": "Clear Scan", "slow": "Slow", "off": "Off", "auto": "Auto"],
                usual: ["speed", "angle", "cls", "slow", "off", "auto"]),
        Control(key: .aperture, label: "Iris", group: "Exposure", paths: ["Oav", "Oirisinfo.Ovalue", "Oiris.Ovalue"], properties: ["av"], step: "iris"),
        Control(key: .irisMode, label: "Iris mode", group: "Exposure", paths: ["Oam", "Oirisinfo.Omode", "Oiris.Omode"], properties: ["am"],
                names: ["maniris": "Manual", "autoiris": "Auto", "manual": "Manual", "auto": "Auto"], usual: ["maniris", "autoiris"]),
        Control(key: SettingKey(rawValue: "aeshift"), label: "AE shift", group: "Exposure", paths: ["Oaesinfo.Ovalue", "Oaes.Ovalue"], properties: ["aes"], step: "aes"),
        Control(key: .fullAuto, label: "Full auto", group: "Exposure", paths: ["Ofullauto"], properties: ["fullauto"], names: ["on": "On", "off": "Off"], usual: ["off", "on"]),
        Control(key: .whiteBalance, label: "White balance", group: "Color", paths: ["Owbm", "Owbinfo.Omode"], properties: ["wbm"],
                names: ["awb": "Auto", "kelvin": "Kelvin", "daylight": "Daylight", "tungsten": "Tungsten", "seta": "Set A", "setb": "Set B"],
                usual: ["awb", "kelvin", "daylight", "tungsten", "seta", "setb"]),
        Control(key: .colorTemperature, label: "Temperature", group: "Color", paths: ["Owbv", "Owbinfo.Ovalue.kelvinvalue", "Owbinfo.Okelvin.kelvinvalue"], properties: ["wbv", "wbvk"]),
        Control(key: .colorCompensation, label: "CC", group: "Color", paths: ["Owbcc", "Owbinfo.Ovalue.ccvalue", "Owbinfo.Okelvin.ccvalue"], properties: ["wbcc", "wbvcc"]),
        Control(key: SettingKey(rawValue: "custompicture"), label: "Custom picture", group: "Color", paths: ["Ocp", "Ocpinfo.Ovalue", "Ocpfile"], properties: ["cp", "cpfile"]),
        Control(key: .focusMode, label: "AF operation", group: "Focus", paths: ["Oafm", "Ofocusinfo.Oafmode"], properties: ["afm"],
                names: ["continuous": "Continuous", "off": "Manual", "oneshot": "One-Shot"], usual: ["off", "continuous"]),
        Control(key: SettingKey(rawValue: "facedetection"), label: "Face detection", group: "Focus", paths: ["Ofdat", "Ofocusinfo.Ofacedat"], properties: ["fdat"],
                names: ["on": "On", "off": "Off", "non": "Not available"], usual: ["off", "on"]),
    ]

    private func node(_ control: Control) -> JSONValue? { control.paths.lazy.compactMap { tree[$0] }.first }

    /// The plain value, also from nodes such as {"pv": "180.00", "en": 1}.
    private func value(_ node: JSONValue?) -> String? { node?["pv"]?.text ?? node?.text }

    func value(_ control: Control) -> String? { value(node(control)) }

    /// The name that the camera gave a list for.
    func listedProperty(_ control: Control) -> String? { control.properties.first { choices[$0]?.isEmpty == false } }

    func setting(_ control: Control) -> CameraSetting? {
        guard let node = node(control), let value = value(node), value != "non" || control.key != .fullAuto else { return nil }
        let isEnabled = node["en"]?.integer != 0
        let listed = listedProperty(control).flatMap { choices[$0] }
        let list = listed ?? (control.usual.contains { Self.isSame($0, value) } ? control.usual : [])
        let isStepped = listed == nil && control.usual.isEmpty && control.step != nil
        // The current value may be missing from the list, for example between two steps.
        let current = list.first { Self.isSame($0, value) } ?? value
        return CameraSetting(key: control.key, label: control.label, group: control.group, value: current, choices: list,
                             isReadOnly: !isEnabled || (list.isEmpty && !isStepped), isStepped: isStepped, format: format(control))
    }

    private func format(_ control: Control) -> ValueFormat {
        if let names = control.names { return .named(names) }
        func mode(_ key: SettingKey) -> String { Self.controls.first { $0.key == key }.flatMap(value)?.lowercased() ?? "" }
        switch control.key {
        case .aperture: return .aperture
        case .colorTemperature: return .kelvin
        case .iso: return mode(.isoMode).contains("gain") ? .gain : .plain
        case .shutterSpeed:
            let shutter = mode(.shutterMode)
            return shutter == "angle" ? .angle : shutter.hasPrefix("cl") ? .hertz : .plain
        default: return .plain
        }
    }

    /// The same value is written differently: “[850]” and “850”, “F2.8” and “2.8”, “180.00” and “180”.
    static func isSame(_ a: String, _ b: String) -> Bool {
        func plain(_ text: String) -> String {
            var text = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]() ")).lowercased()
            for unit in ["db", "hz", "k", "°"] where text.hasSuffix(unit) && Double(text.dropLast(unit.count)) != nil { text = String(text.dropLast(unit.count)) }
            if let first = text.first, "ft".contains(first), Double(text.dropFirst()) != nil { text = String(text.dropFirst()) }
            return Double(text).map { String($0) } ?? text
        }
        return plain(a) == plain(b)
    }

    /// Changes when the lists of values may have changed: with every mode, and when a value is not in its list.
    var listBasis: [String] {
        let modes = [SettingKey.shutterMode, .isoMode, .whiteBalance, .baseISO, .irisMode, SettingKey(rawValue: "custompicture")]
        return Self.controls.compactMap { control in
            guard let value = value(control) else { return nil }
            if modes.contains(control.key) { return "\(control.key.rawValue)=\(value)" }
            guard let list = listedProperty(control).flatMap({ choices[$0] }), !list.contains(where: { Self.isSame($0, value) }) else { return nil }
            return "\(control.key.rawValue)=\(value)"
        }
    }

    // MARK: - All settings

    /// Known settings first, then everything else the camera reports, read-only. That shows what a firmware offers beyond the known names.
    var settings: [CameraSetting] {
        var result = Self.controls.compactMap(setting)
        if let power { result.append(CameraSetting(key: .battery, label: "Battery", group: "Status", value: power, choices: [], isReadOnly: true)) }
        let known = Set(Self.controls.flatMap(\.paths).map { String($0.prefix { $0 != "." }) } + ["Opower", "Omedia", "Ocf", "Ofocusinfo", "Ozoom"])
        if case .object(let table) = tree {
            for name in table.keys.sorted() where name.first == "O" && !known.contains(name) {
                guard let text = value(table[name]) ?? value(table[name]?["Ovalue"]), !text.isEmpty else { continue }
                result.append(CameraSetting(key: SettingKey(rawValue: name), label: String(name.dropFirst()), group: "Also Reported", value: text, choices: [], isReadOnly: true))
            }
        }
        return result
    }

    private var power: String? {
        if let battery = tree["Opower.Obatt"] {
            guard let percent = battery["percent"]?.integer else { return battery["percent"]?.text == "non" ? "External" : nil }
            return battery["rtime"]?.integer.map { $0 > 0 ? "\(percent)% · \($0) min" : "\(percent)%" } ?? "\(percent)%"
        }
        // Bars from 1 to 4, or -1 with a power adapter.
        guard let bars = tree["batt"]?.integer else { return nil }
        return bars < 0 ? "External" : "\(min(4, bars) * 25)%"
    }

    // MARK: - Status

    var status: CameraStatus {
        if refusesControl { return CameraStatus(recording: .unknown, recordingText: "MEDIA", slots: slots) }
        let text = tree["rec"]?.text ?? ""
        return CameraStatus(recording: Self.recording(text), recordingText: Self.recordingLabel(text), timecode: timecode, format: Self.formats[tree["recfmt"]?.text ?? ""], slots: slots)
    }

    /// Known words: Rec, Stby, pre_rec, pre_rec_stby, pre_rec_rec, frm_rec, IntRec, sf_stby, off.
    static func recording(_ text: String) -> CameraStatus.Recording {
        let word = text.lowercased().replacingOccurrences(of: "_", with: "")
        if word.hasSuffix("rec"), word != "prerec" { return .recording }
        // Between two frames of an interval the display of the camera says WAIT, and the clip goes on.
        if word.hasSuffix("wait") { return .recording }
        return word.hasSuffix("stby") || ["prerec", "frm", "int", "sfoff", "sf", "off"].contains(word) ? .standby : .unknown
    }

    /// Written like on the camera's display.
    static func recordingLabel(_ text: String) -> String {
        let word = text.lowercased().replacingOccurrences(of: "_", with: "")
        let mode = ["pre": "PRE", "frm": "FRM", "int": "INT", "sf": "S&F"].first { word.hasPrefix($0.key) }?.value
        switch recording(text) {
        case .recording: return [mode, word.hasSuffix("wait") ? "WAIT" : "REC"].compactMap(\.self).joined(separator: " ")
        case .standby: return [mode, "STBY"].compactMap(\.self).joined(separator: " ")
        case .unknown: return text.uppercased()
        }
    }

    private static let formats = ["xf-avc": "XF-AVC", "xfavc": "XF-AVC", "hevc": "MP4 (HEVC)", "mp4": "MP4", "raw": "Cinema RAW Light"]

    private var timecode: String? {
        guard let text = tree["tc"]?.text, !text.isEmpty else { return nil }
        guard text.count == 8, text.allSatisfy(\.isNumber) else { return text }
        let digits = Array(text)
        return stride(from: 0, to: 8, by: 2).map { String(digits[$0...($0 + 1)]) }.joined(separator: ":")
    }

    private var slots: [CameraStatus.Slot] {
        if let media = tree["Omedia"] {
            return [("A", "Osda"), ("A", "Ocfa"), ("A", "Ocfe"), ("B", "Osdb"), ("B", "Osd")].compactMap { name, key in
                guard let slot = media[key], let state = slot["state"]?.text else { return nil }
                let meaning: CameraStatus.Slot.State = switch state { case "normal": .ready; case "n": .empty; case "protect": .protected; default: .unknown }
                return CameraStatus.Slot(name: name, state: meaning, minutes: slot["rtime"]?.integer.flatMap { $0 >= 0 ? $0 : nil }, isSelected: slot["select"]?.integer == 1)
            }
        }
        guard let cards = tree["Ocf"] else { return [] }
        return [("A", "artime"), ("B", "brtime")].compactMap { name, key in
            cards[key]?.integer.map { CameraStatus.Slot(name: name, state: $0 < 0 ? .empty : .ready, minutes: $0 < 0 ? nil : $0, isSelected: cards["sel"]?.text == name) }
        }
    }

    /// The camera is on the network, but cannot be controlled right now, for example in MEDIA mode.
    var refusesControl: Bool { tree["mode"]?.text?.lowercased() == "nonctrl" }
}
