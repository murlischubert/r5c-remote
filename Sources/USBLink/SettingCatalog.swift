import CameraCore

/// Turns libgphoto2 names into readable labels and groups. Unknown settings stay available under “More”.
enum SettingCatalog {
    private static let groups: [(name: String, settings: [(key: String, label: String)])] = [
        ("Exposure", [("autoexposuremodedial", "Mode dial"), ("autoexposuremode", "Mode"), ("iso", "ISO"), ("shutterspeed", "Shutter"), ("aperture", "Aperture"),
                      ("exposurecompensation", "Compensation"), ("meteringmode", "Metering"), ("aeb", "Auto bracketing")]),
        ("Focus", [("focusmode", "AF operation"), ("afmethod", "AF area"), ("subjectdetection", "Subject to detect"), ("eyedetection", "Eye detection"), ("continuousaf", "Continuous AF")]),
        ("Focus Bracketing", [("focusbracketing", "In camera"), ("focusbracketingshots", "Shots"), ("focusbracketingincrement", "Increment"),
                              ("focusbracketingsmoothing", "Smooth exposure"), ("focusbracketingcomposite", "Depth composite")]),
        ("Drive", [("drivemode", "Drive mode"), ("shuttertype", "Shutter mode"), ("silentshutter", "Silent shutter")]),
        ("Color", [("whitebalance", "White balance"), ("colortemperature", "Temperature"), ("whitebalanceadjusta", "WB shift A/B"), ("whitebalanceadjustb", "WB shift G/M"),
                   ("picturestyle", "Picture style"), ("colorspace", "Color space"), ("alomode", "Lighting optimizer"), ("highisonr", "High ISO NR")]),
        ("Image", [("imageformat", "Format"), ("imageformatsd", "Format SD"), ("imageformatcf", "Format CF"), ("aspectratio", "Aspect ratio")]),
        ("Camera", [("ownername", "Owner"), ("artist", "Artist"), ("copyright", "Copyright"), ("nickname", "Nickname"), ("autopoweroff", "Auto power off")]),
        ("Status", [("batterylevel", "Battery"), ("lensname", "Lens"), ("availableshots", "Shots left"), ("shuttercounter", "Shutter count"), ("deviceversion", "Firmware")]),
    ]

    /// Managed by the app itself, meaningless here, or personal (serial numbers). libgphoto2 also lists raw numbers and internal switches of
    /// EOS cameras, as the lists of the EOS R, R5, R6 Mark III and R7 in its project show; they do nothing a photographer could use.
    private static let hidden: Set<String> = [
        "capturetarget", "capture", "viewfinder", "output", "evfmode", "movierecordtarget", "datetime", "datetimeutc", "syncdatetime", "syncdatetimeutc",
        "serialnumber", "eosserialnumber", "manufacturer", "vendorextension", "model", "cameramodel", "ptpversion", "dpofversion",
        "customfuncex", "focusarea", "remotemode", "eventmode", "zoomspeed", "storageid", "depthoffield", "testolc", "oneshotrawon",
        // Read or set by the app itself, for the focus frames, clicks in the picture and photos without focusing.
        "eosafframe", "eosafframes", "eosviewfinderhistogram", "autofocus",
        "strobofiring", "flashcharged", "mirrorlockstatus", "mirrordownstatus", "eosmovieswitch", "whitebalancexa", "whitebalancexb", "Battery Level",
    ]

    /// Every setting that has a label of its own, for tests of the help texts.
    static var named: [String] { groups.flatMap { $0.settings.map(\.key) } }

    /// Values that are shown with their unit, because the camera gives bare numbers.
    private static let formats: [String: ValueFormat] = [
        SettingKey.driveMode.rawValue: .named(DriveMode.names), SettingKey.exposureCompensation.rawValue: .stops, SettingKey.shutterSpeed.rawValue: .shutter,
        "autopoweroff": .duration, "colortemperature": .kelvin, ShutterType.key.rawValue: .named(ShutterType.names),
    ]

    /// Left out of reports.
    static let personal: Set<String> = ["serialnumber", "eosserialnumber", "ownername", "artist", "copyright", "nickname"]

    /// `model` is the name the camera reports, for lists that libgphoto2 does not take from the camera.
    static func settings(_ raw: [HelperSetting], model: String? = nil) -> [CameraSetting] {
        let raw = raw.filter { item in !isUnknown(item.value) || item.choices.contains { !isUnknown($0) } }.map { tailored($0, model: model) }
        let byName = Dictionary(raw.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var known = hidden
        var result: [CameraSetting] = []
        for group in groups {
            for (key, label) in group.settings {
                known.insert(key)
                if let item = byName[key] { result.append(setting(item, label: label, group: group.name)) }
            }
        }
        result += raw.filter { !known.contains($0.name) }.map { setting($0, label: $0.label, group: "More") }
        return result
    }

    /// libgphoto2 writes values it has no name for as “Unknown value 0x…”.
    private static func isUnknown(_ value: String) -> Bool { value.hasPrefix("Unknown value") && value != ShutterType.mechanical }

    /// libgphoto2 offers all modes it knows of, 35 for EOS cameras. The EOS R5 C has those of its manual, and the current one is kept in any case.
    private static func tailored(_ item: HelperSetting, model: String?) -> HelperSetting {
        guard item.name == SettingKey.exposureMode.rawValue, let model, model.replacingOccurrences(of: " ", with: "").localizedCaseInsensitiveContains("EOSR5C") else { return item }
        return HelperSetting(name: item.name, label: item.label, value: item.value, choices: item.choices.filter { ExposureMode.eosR5C.contains($0) || $0 == item.value }, isReadOnly: item.isReadOnly)
    }

    static func setting(_ item: HelperSetting) -> CameraSetting {
        for group in groups {
            if let entry = group.settings.first(where: { $0.key == item.name }) { return setting(item, label: entry.label, group: group.name) }
        }
        return setting(item, label: item.label, group: "More")
    }

    private static func setting(_ item: HelperSetting, label: String, group: String) -> CameraSetting {
        CameraSetting(key: SettingKey(rawValue: item.name), label: label, group: group, value: item.value, choices: item.choices, isReadOnly: item.isReadOnly, format: formats[item.name])
    }
}
