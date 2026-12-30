import CameraCore
import Foundation

extension StudioCheck {
    /// What works best for a job in PHOTO, compared with the camera. Only suggestions: every photo can be taken without them.
    /// `exposure` is the time in seconds that a night photo should take, as far as the app has worked it out, and `longest` what fits into the interval of a time-lapse.
    static func photo(for workflow: Workflow, _ choices: WorkflowSettings, settings: [CameraSetting], exposure: Double? = nil, longest: Double? = nil) -> [StudioCheck] {
        func find(_ key: SettingKey) -> CameraSetting? { settings.first { $0.key == key } }
        let mode = find(.exposureMode) ?? find(.modeDial)

        func program(_ wanted: ExposureMode, or others: [ExposureMode] = [], target: String, _ reason: String) -> StudioCheck? {
            make(mode, .program, "Program", target: target, reason: reason, fits: { ([wanted] + others).contains(ExposureMode($0)) }, best: { $0.first { ExposureMode($0) == wanted } })
        }
        func iso(_ range: ClosedRange<Double>, best: Double, target: String, _ reason: String) -> StudioCheck? {
            make(find(.iso), .iso, "ISO", target: target, reason: reason, fits: { Double($0).map(range.contains) ?? false }, best: nearest(best) { Double($0) })
        }
        func aperture(_ range: ClosedRange<Double>, best: Double, target: String, _ reason: String) -> StudioCheck? {
            // Not every lens has the best value.
            make(find(.aperture), .aperture, "Aperture", target: target, reason: reason, fits: { Double($0).map(range.contains) ?? false }, best: { list in nearest(best) { Double($0) }(list.filter { Double($0).map(range.contains) ?? false }) })
        }
        /// The values on the dial are rounded, so a little more or less counts as the same.
        func shutter(_ range: ClosedRange<Double>, best: Double, target: String, _ reason: String) -> StudioCheck? {
            let wide = range.lowerBound * 0.97...range.upperBound * 1.03
            return make(find(.shutterSpeed), .shutter, "Shutter", target: target, reason: reason, fits: { ShutterSpeed.seconds($0).map(wide.contains) ?? false },
                        best: { list in list.compactMap { text in ShutterSpeed.seconds(text).map { (text, $0) } }.filter { wide.contains($0.1) }.min { abs(log2($0.1 / best)) < abs(log2($1.1 / best)) }?.0 })
        }
        func balance(_ names: [String], target: String, _ reason: String) -> StudioCheck? {
            make(find(.whiteBalance), .whiteBalance, "White balance", target: target, reason: reason, fits: { !$0.lowercased().contains("auto") && !$0.lowercased().contains("awb") },
                 best: { list in names.lazy.compactMap { name in list.first { $0.lowercased() == name.lowercased() } }.first })
        }
        let raw = make(find(SettingKey(rawValue: "imageformat")), .quality, "Format", target: "RAW", reason: "RAW keeps everything the sensor has seen. White balance, highlights and shadows can still be changed later.",
                       fits: { $0.lowercased().contains("raw") }, best: { list in list.first { $0 == "RAW" } ?? list.first { $0.lowercased() == "craw" } ?? list.first { $0.lowercased().contains("raw") } })
        /// Only on cameras that report it. For the others, the guide asks for it in a tip.
        let shutterType = make(find(SettingKey(rawValue: "shuttertype")), .shutterType, "Shutter mode", target: "1st curtain or mechanical", reason: "The electronic shutter cannot use flash, ends at 0.5 s and shows stripes under many LED lamps.",
                               fits: { !($0.lowercased().contains("electronic") && !$0.lowercased().contains("first") && !$0.lowercased().contains("1st")) }, best: { list in list.first { $0.lowercased().contains("first") || $0.lowercased().contains("1st") } ?? list.first { $0.lowercased().contains("mechanical") } })
        /// The camera counts zero, or the largest number it knows, as never.
        let never = ["0", "65535", "4294967295", "disable", "off"]
        let staysOn = make(find(SettingKey(rawValue: "autopoweroff")), .power, "Auto power off", target: "Off", reason: "The camera must not switch itself off during a long series.", fits: { never.contains($0.lowercased()) }, best: { list in list.first { never.contains($0.lowercased()) } })
        let fixedColor = "Automatic white balance decides anew for every photo, so a set does not match."
        let isManual = ExposureMode(mode?.value) == .manual, isAutoISO = find(.iso)?.value.lowercased() == "auto"

        let checks: [StudioCheck?] = switch workflow {
        case .studio:
            switch choices.light {
            case .flash: [
                program(.manual, target: "M", "The camera cannot measure a flash that has not fired yet, so only M gives the same exposure every time."),
                shutter(1.0 / 200...1.0 / 60, best: 1.0 / 160, target: "1/60 to 1/200", "With flash, the mechanical shutter of the R5 C reaches 1/200 s and the electronic first curtain 1/250 s. Shorter times leave a dark stripe, longer ones let in the light of the room."),
                iso(100...400, best: 100, target: "100", "The lowest noise and the most room in the highlights. Set the brightness with the power of the flash and the aperture."),
                balance(["Flash", "Color Temperature", "Daylight"], target: "Flash", fixedColor), raw, shutterType,
            ]
            case .lamps: [
                program(.manual, target: "M", "Lamps do not change, so the exposure should not either."),
                iso(100...800, best: 200, target: "100 to 800", "Low noise. Continuous light is weaker than flash, so a little more is fine."),
                balance(["Color Temperature", "Tungsten", "Daylight"], target: "fixed", fixedColor), raw,
            ]
            case .window: [
                program(.aperturePriority, or: [.manual], target: "Av or M", "The light from outside changes. Av keeps the depth of field and lets the camera follow the light."),
                balance(["Daylight", "Cloudy", "Color Temperature"], target: "Daylight", fixedColor), raw,
            ]
            }
        case .action: [
            program(.shutterPriority, or: [.manual, .flexible], target: "Tv", "You decide how much motion freezes, the camera follows the light."),
            shutter(0.0001...1.0 / 1000, best: 1.0 / 1000, target: "1/1000 or shorter", "Freezes people and animals. High speed + also needs 1/1000 s or shorter, an open aperture and a battery above 60%."),
            make(find(.iso), .iso, "ISO", target: "Auto", reason: "Short times need light, and the light changes faster than you can turn a dial.", fits: { $0.lowercased() == "auto" }, best: { list in list.first { $0.lowercased() == "auto" } }),
            make(find(.focusMode), .tracking, "AF", target: "AI Servo", reason: "Keeps following the subject. One Shot stays where it was.", fits: { $0.lowercased().contains("servo") }, best: { list in list.first { $0.lowercased().contains("servo") } }),
        ]
        case .macro: [
            program(.manual, target: "M", "The camera would measure every photo of the stack again."),
            iso(100...400, best: 100, target: "100", "On a tripod there is all the time in the world, so take the lowest noise."),
            macroAperture(choices.macro, find(.aperture)),
            balance(["Color Temperature", "Daylight", "Flash"], target: "fixed", fixedColor), raw, shutterType,
        ]
        case .hdr: [
            program(.manual, target: "M", "Only the shutter speed changes, over the whole range of the camera. Av works too, but there the bracket ends at ±3 EV."),
            iso(100...400, best: 100, target: "100", "The most range in every photo, and the dark ones get no noise."),
            aperture(5.6...11, best: 8, target: "f/5.6 to f/11", "Sharp from the foreground to the horizon, and still sharp in the pixels."),
            balance(["Daylight", "Color Temperature", "Cloudy"], target: "fixed", "All photos of the bracket need the same color."), raw,
        ]
        case .night: night(choices, exposure: exposure, find: find, program: { program($0, or: $1, target: $2, $3) }, iso: { iso($0, best: $1, target: $2, $3) }, aperture: { aperture($0, best: $1, target: $2, $3) }, balance: { balance($0, target: $1, $2) }, extra: [raw, shutterType, staysOn])
        case .timeLapse: [
            program(.manual, target: "M", "Every other mode measures each photo again, and the movie flickers."),
            make(find(.iso), .iso, "ISO", target: "fixed", reason: "With Auto, the brightness jumps from photo to photo.", fits: { Double($0) != nil }, best: { list in list.first { $0 == "100" } ?? list.first { Double($0) != nil } }),
            isManual ? timeLapseShutter(choices.timeLapse, longest: longest ?? choices.timeLapse.longestExposure) { shutter($0, best: $1, target: $2, $3) } : nil,
            balance(["Daylight", "Cloudy", "Color Temperature"], target: "fixed", "Automatic white balance changes the color of the sky from photo to photo."), staysOn,
        ]
        case .stopMotion: [
            program(.manual, target: "M", "Your shadow would change the exposure of every other mode."),
            make(find(.iso), .iso, "ISO", target: "fixed", reason: "With Auto, the brightness jumps from frame to frame.", fits: { Double($0) != nil }, best: { list in list.first { $0 == "100" } ?? list.first { Double($0) != nil } }),
            balance(["Tungsten", "Color Temperature", "Daylight"], target: "fixed", "Your shirt would change the automatic white balance."),
        ]
        case .film: [
            program(.manual, target: "M", "The same exposure for the whole roll, or no two frames match."),
            iso(100...100, best: 100, target: "100", "Dense parts of a negative get very little light, so every bit of noise shows."),
            aperture(5.6...8, best: 8, target: "f/5.6 to f/8", "Sharp up to the corners, with a little room for film that is not quite flat."),
            raw, shutterType,
        ]
        case .liveMovie: [
            program(.manual, target: "M", "The brightness would change during the recording."),
            isManual ? shutter(1.0 / 60...1.0 / 50, best: 1.0 / 50, target: "1/50 or 1/60", "Half of a frame at 25 or 30 frames per second, so that motion looks natural. It also stops lamps from flickering: 1/50 s where the mains has 50 Hz, 1/60 s at 60 Hz.") : nil,
            isAutoISO ? make(find(.iso), .iso, "ISO", target: "fixed", reason: "With Auto, the brightness changes during the recording.", fits: { Double($0) != nil }, best: { list in list.first { $0 == "400" } ?? list.first { Double($0) != nil } }) : nil,
            balance(["Color Temperature", "Daylight", "Tungsten"], target: "fixed", "Automatic white balance drifts during the recording."),
        ]
        default: []
        }
        return checks.compactMap(\.self)
    }

    /// The closer the lens gets, the more a small opening blurs, so the best aperture depends on the scale.
    private static func macroAperture(_ macro: MacroPlan, _ setting: CameraSetting?) -> StudioCheck? {
        let best = macro.bestApertures, middle = (best.lowerBound * best.upperBound).squareRoot()
        let works = macro.effectiveAperture(best.upperBound).formatted(.number.precision(.significantDigits(2)).locale(Locale(identifier: "en_US")))
        func text(_ value: Double) -> String { "f/" + value.formatted(.number.locale(Locale(identifier: "en_US"))) }
        return make(setting, .aperture, "Aperture", target: best.lowerBound == 5.6 && best.upperBound < 7 ? "about f/5.6" : "\(text(best.lowerBound)) to \(text(best.upperBound))",
                    reason: "Close up, the lens works like one with a smaller opening: at this scale, \(text(best.upperBound)) blurs fine detail like f/\(works) far away. The stack makes the depth anyway.",
                    fits: { Double($0).map(best.contains) ?? false }, best: { list in nearest(middle) { Double($0) }(list.filter { Double($0).map(best.contains) ?? false }) })
    }

    /// Either smooth or crisp, and always short enough for the interval.
    private static func timeLapseShutter(_ lapse: TimeLapsePlan, longest: Double, _ shutter: (ClosedRange<Double>, Double, String, String) -> StudioCheck?) -> StudioCheck? {
        guard lapse.isSmooth, longest > 0.2 else {
            return shutter(0.0001...longest, min(1.0 / 60, longest), "under \(seconds(longest))", "The camera needs about a second to save each photo. If the exposure is longer than what remains, photos are missing.")
        }
        let best = min(longest, lapse.naturalExposure)
        return shutter(best / 2...longest, best, "about \(seconds(best))", "Everything that moves blurs from one photo to the next, so the movie runs smoothly. By day, a dark filter (ND) makes this possible.")
    }

    private static func night(_ choices: WorkflowSettings, exposure: Double?, find: (SettingKey) -> CameraSetting?, program: (ExposureMode, [ExposureMode], String, String) -> StudioCheck?,
                              iso: (ClosedRange<Double>, Double, String, String) -> StudioCheck?, aperture: (ClosedRange<Double>, Double, String, String) -> StudioCheck?,
                              balance: ([String], String, String) -> StudioCheck?, extra: [StudioCheck?]) -> [StudioCheck?] {
        let needsBulb = (exposure ?? 0) > 30, wanted = needsBulb ? ExposureMode.bulb : .manual
        let mode = program(wanted, needsBulb ? [] : [.bulb], needsBulb ? "BULB" : "M", needsBulb ? "The camera itself ends at 30 seconds. In BULB, the app opens and closes the shutter." : "The camera cannot measure a dark sky.")
        // “Wide open” is the smallest number the lens offers.
        let widest = find(.aperture)?.choices.compactMap(Double.init).min()
        switch choices.night {
        case .stars: return [
            mode,
            widest.flatMap { widest in aperture(widest...max(widest, 2.8), widest, "wide open", "Stars are points, so only the opening of the lens makes them brighter.") },
            iso(1600...6400, 3200, "1600 to 6400", "Bright enough for the Milky Way. Several photos can be combined against the noise."),
            balance(["Daylight", "Color Temperature", "Tungsten"], "fixed", "All photos of the night get the same color."),
        ] + extra
        case .trails: return [
            mode,
            // Long lenses do not open as far as f/5.6.
            aperture((widest ?? 2.8)...max(widest ?? 2.8, 5.6), 4, (widest ?? 2.8) > 5.6 ? "wide open" : "f/5.6 or wider", "Bright enough for many stars. A little below the widest opening, most lenses are sharper."),
            iso(200...1600, 400, "200 to 1600", "Trails collect light over many photos, so less is needed than for points."),
            balance(["Daylight", "Color Temperature", "Tungsten"], "fixed", "All photos of the trail need the same color."),
        ] + extra
        case .light: return [
            mode,
            iso(100...100, 100, "100", "The longer the exposure may take, the smoother the water."),
            aperture(8...16, 11, "f/8 to f/16", "Lets the exposure take longer. By day, a dark filter (ND) is needed as well."),
            balance(["Daylight", "Color Temperature", "Cloudy"], "fixed", "Dark filters mislead the automatic white balance."),
        ] + extra
        }
    }

    private static func nearest(_ goal: Double, _ value: @escaping (String) -> Double?) -> ([String]) -> String? {
        { list in list.compactMap { text in value(text).map { (text, $0) } }.min { abs($0.1 - goal) < abs($1.1 - goal) }?.0 }
    }

    private static func seconds(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) + " s" }
}
