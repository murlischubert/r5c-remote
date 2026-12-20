import CameraCore

/// Turns libgphoto2 names into readable labels and groups. Unknown settings stay available under “More”.
enum SettingCatalog {
    private static let groups: [(name: String, settings: [(key: String, label: String)])] = [
        ("Exposure", [("autoexposuremodedial", "Mode dial"), ("autoexposuremode", "Mode"), ("iso", "ISO"), ("shutterspeed", "Shutter"), ("aperture", "Aperture"),
                      ("exposurecompensation", "Compensation"), ("meteringmode", "Metering"), ("aeb", "Auto bracketing")]),
        ("Focus", [("focusmode", "AF operation"), ("afmethod", "AF area"), ("continuousaf", "Continuous AF")]),
        ("Focus Bracketing", [("focusbracketing", "In camera"), ("focusbracketingshots", "Shots"), ("focusbracketingincrement", "Increment"),
                              ("focusbracketingsmoothing", "Smooth exposure"), ("focusbracketingcomposite", "Depth composite")]),
        ("Drive", [("drivemode", "Drive mode"), ("shuttertype", "Shutter type"), ("silentshutter", "Silent shutter")]),
        ("Color", [("whitebalance", "White balance"), ("colortemperature", "Temperature"), ("whitebalanceadjusta", "WB shift A/B"), ("whitebalanceadjustb", "WB shift G/M"),
                   ("picturestyle", "Picture style"), ("colorspace", "Color space"), ("alomode", "Lighting optimizer"), ("highisonr", "High ISO NR")]),
        ("Image", [("imageformat", "Format"), ("imageformatsd", "Format SD"), ("imageformatcf", "Format CF"), ("aspectratio", "Aspect ratio")]),
        ("Camera", [("ownername", "Owner"), ("artist", "Artist"), ("copyright", "Copyright"), ("nickname", "Nickname"), ("autopoweroff", "Auto power off")]),
        ("Status", [("batterylevel", "Battery"), ("lensname", "Lens"), ("availableshots", "Shots left"), ("shuttercounter", "Shutter count"), ("deviceversion", "Firmware")]),
    ]

    /// Managed by the app itself, meaningless here, or personal (serial numbers).
    private static let hidden: Set<String> = [
        "capturetarget", "capture", "viewfinder", "output", "evfmode", "movierecordtarget", "datetime", "datetimeutc", "syncdatetime", "syncdatetimeutc",
        "serialnumber", "eosserialnumber", "manufacturer", "vendorextension", "model", "ptpversion", "dpofversion",
    ]

    /// Left out of reports.
    static let personal: Set<String> = ["serialnumber", "eosserialnumber", "ownername", "artist", "copyright", "nickname"]

    static func settings(_ raw: [HelperSetting]) -> [CameraSetting] {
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

    static func setting(_ item: HelperSetting) -> CameraSetting {
        for group in groups {
            if let entry = group.settings.first(where: { $0.key == item.name }) { return setting(item, label: entry.label, group: group.name) }
        }
        return setting(item, label: item.label, group: "More")
    }

    private static func setting(_ item: HelperSetting, label: String, group: String) -> CameraSetting {
        CameraSetting(key: SettingKey(rawValue: item.name), label: label, group: group, value: item.value, choices: item.choices, isReadOnly: item.isReadOnly,
                      format: item.name == SettingKey.driveMode.rawValue ? .named(DriveMode.names) : nil)
    }
}
