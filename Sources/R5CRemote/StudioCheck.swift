import CameraCore

/// One rule of common studio practice, compared with what the camera reports.
struct StudioCheck: Identifiable, Equatable {
    enum Kind: String, CaseIterable { case manual, shutterMode, shutter, isoMode, baseISO, iso, irisMode, whiteBalance, kelvin, compensation, program, aperture, tracking, quality, shutterType, power }
    enum State: Equatable {
        case fits, differs, unknown
        /// It differs, and somebody wants it that way.
        case kept
    }
    struct Change: Equatable { let key: SettingKey; let value: String }

    let kind: Kind
    /// The setting of the camera this is about.
    let key: SettingKey
    let title: String
    /// Why this is the standard, shown as a tool tip.
    let reason: String
    let target: String
    let current: String
    let state: State
    /// What to send to the camera, empty if it fits or cannot be set remotely.
    let changes: [Change]
    var id: Kind { kind }

    /// The same suggestion for somebody who has decided against it.
    var asKept: StudioCheck { StudioCheck(kind: kind, key: key, title: title, reason: reason, target: target, current: current, state: .kept, changes: []) }

    /// `fits` decides about the current value, `best` picks one from the camera's list. `nil` if the camera does not have this setting.
    static func make(_ setting: CameraSetting?, _ kind: Kind, _ title: String, target: String, reason: String, fits: (String) -> Bool, best: ([String]) -> String?) -> StudioCheck? {
        guard let setting else { return nil }
        let state: State = fits(setting.value) ? .fits : .differs
        // If the nearest value of the camera is set already, there is nothing left to send.
        let choice = state == .differs && !setting.isReadOnly ? best(setting.choices).flatMap { $0 == setting.value ? nil : $0 } : nil
        let change = choice.map { [Change(key: setting.key, value: $0)] } ?? []
        return StudioCheck(kind: kind, key: setting.key, title: title, reason: reason, target: target, current: setting.displayValue, state: state, changes: change)
    }

    static func all(for project: ShootProject, settings: [CameraSetting]) -> [StudioCheck] {
        func find(_ key: SettingKey) -> CameraSetting? { settings.first { $0.key == key } }
        func check(_ kind: Kind, _ title: String, _ key: SettingKey, target: String, reason: String, fits: (String) -> Bool, best: ([String]) -> String?) -> StudioCheck? {
            make(find(key), kind, title, target: target, reason: reason, fits: fits, best: best)
        }
        func nearest(_ goal: Double) -> ([String]) -> String? {
            { list in list.compactMap { text in number(text).map { (text, $0) } }.min { abs($0.1 - goal) < abs($1.1 - goal) }?.0 }
        }
        func one(of words: String...) -> ([String]) -> String? { { list in list.first { words.contains($0.lowercased()) } } }

        let shutterMode = find(.shutterMode)?.value.lowercased(), angle = project.shutterAngle, base = project.baseISO, balance = find(.whiteBalance)?.value.lowercased()
        let angleText = ValueFormat.angle.text(String((angle * 10).rounded() / 10))
        var checks: [StudioCheck?] = [
            check(.manual, "Full auto", .fullAuto, target: "Off", reason: "Automatic exposure changes the picture within a take.", fits: { $0 == "off" }, best: one(of: "off")),
            check(.shutterMode, "Shutter mode", .shutterMode, target: "Angle", reason: "An angle keeps motion the same at every frame rate.", fits: { $0.lowercased() == "angle" }, best: one(of: "angle")),
        ]
        if shutterMode == "angle" || shutterMode == nil {
            checks.append(check(.shutter, "Shutter", .shutterSpeed, target: angleText,
                                reason: project.light == .steady ? "180° gives the motion blur people know from the cinema."
                                    : project.flickersAtAnyAngle ? "At this speed, no angle hides lamps on \(project.light.rawValue). Record at 100 frames per second or slower, or use flicker-free light."
                                    : "The angle nearest to 180° that does not flicker under \(project.light.rawValue).",
                                // The camera rounds angles, and its list may only have a neighbour.
                                fits: { value in number(value).map { abs($0 - angle) < 1 } ?? false }, best: nearest(angle)))
        }
        checks += [
            check(.isoMode, "ISO mode", .isoMode, target: "Manual", reason: "Automatic ISO changes noise and brightness within a take.", fits: { !$0.lowercased().contains("auto") }, best: one(of: "iso", "manual", "gain", "manualgain")),
            check(.baseISO, "Base ISO", .baseISO, target: "\(base)", reason: "The base ISO of \(project.curve.rawValue), where the sensor has its full dynamic range.", fits: { number($0) == Double(base) }, best: { $0.first { number($0) == Double(base) } }),
        ]
        if let iso = find(.iso), iso.format != .gain {
            checks.append(check(.iso, "ISO", .iso, target: "\(base)", reason: "Stay at the base ISO and control the light with lamps, iris and ND filters.", fits: { number($0) == Double(base) }, best: { $0.first { number($0) == Double(base) } }))
        }
        checks += [
            check(.irisMode, "Iris mode", .irisMode, target: "Manual", reason: "Automatic iris changes exposure and depth of field within a take.", fits: { !$0.lowercased().contains("auto") }, best: one(of: "maniris", "manual")),
            check(.whiteBalance, "White balance", .whiteBalance, target: "Kelvin", reason: "Automatic white balance drifts, which is hard to correct in the grade.", fits: { ["kelvin", "daylight", "tungsten", "seta", "setb"].contains($0.lowercased()) }, best: one(of: "kelvin")),
        ]
        if balance == "kelvin" {
            checks.append(check(.kelvin, "Temperature", .colorTemperature, target: "\(project.kelvin) K", reason: "5600 K for daylight, 3200 K for tungsten lamps.",
                                fits: { value in number(value).map { abs($0 - Double(project.kelvin)) <= Double(project.kelvin) * 0.02 } ?? false }, best: nearest(Double(project.kelvin))))
            checks.append(check(.compensation, "CC", .colorCompensation, target: "0", reason: "Start neutral and correct green or magenta only for a reason.", fits: { (number($0) ?? 0) == 0 }, best: { $0.first { number($0) == 0 } }))
        }
        return checks.compactMap(\.self)
    }

    /// Numbers as cameras write them: “[850]”, “180.00”, “5600K”, “±0”.
    static func number(_ text: String) -> Double? { Double(text.filter { $0.isNumber || $0 == "." || $0 == "-" }) }
}
