import CameraCore
import Foundation

/// Camera settings with a name, for example “Studio left” or “Night interview”.
struct CameraPreset: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    /// The names of the settings and the values the camera uses for them.
    var values: [String: String]
    var isPhoto: Bool

    /// In the order in which they have to be sent, because a mode decides which other values exist.
    static let photoKeys = ["autoexposuremode", "iso", "shutterspeed", "aperture", "exposurecompensation", "meteringmode", "focusmode", "afmethod", "subjectdetection", "eyedetection", "drivemode", "shuttertype", "silentshutter", "whitebalance", "colortemperature",
                            "whitebalanceadjusta", "whitebalanceadjustb", "picturestyle", "colorspace", "imageformat", "aspectratio"]
    static let videoKeys = ["fullauto", "shuttermode", "shutterspeed", "isomode", "baseiso", "iso", "irismode", "aperture", "whitebalance", "colortemperature", "colorcompensation"]

    /// For the list, for example “M · ISO 100 · 1/160 · f/8”.
    func summary(_ settings: [CameraSetting]) -> String {
        ["autoexposuremode", "iso", "shutterspeed", "aperture", "colortemperature"].compactMap { key in
            guard let value = values[key], key != "colortemperature" || !isPhoto || values["whitebalance"]?.lowercased().contains("temperature") == true else { return nil }
            let text = settings.first { $0.key.rawValue == key }?.format.text(value) ?? (key == "autoexposuremode" ? ExposureMode.names[value] ?? value : key == "aperture" && Double(value) != nil ? "f/\(value)" : value)
            return key == "iso" && Int(value) != nil ? "ISO \(value)" : text
        }.joined(separator: " · ")
    }
}

extension AppModel {
    /// Presets for the side of the camera that is in use.
    var fittingPresets: [CameraPreset] { presets.filter { $0.isPhoto == (mode != .video) } }

    /// Notes what is set on the camera. What it chooses by itself is left out, because it cannot be set.
    func savePreset(named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let mode = info?.mode else { return }
        let keys = mode == .photo ? CameraPreset.photoKeys : CameraPreset.videoKeys
        let values = Dictionary(settings.filter { keys.contains($0.key.rawValue) && !$0.isReadOnly && !$0.isStepped }.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: { first, _ in first })
        presets.removeAll { $0.name == name && $0.isPhoto == (mode == .photo) }
        presets.append(CameraPreset(name: name, values: values, isPhoto: mode == .photo))
        status = "Saved the preset “\(name)”"
    }

    /// Settings that this camera has, but with another value.
    private func missing(from preset: CameraPreset, _ keys: [String]) -> [CameraSetting] {
        keys.compactMap { name in preset.values[name].flatMap { value in settings.first { $0.key.rawValue == name && $0.value != value } } }
    }

    /// Sets the values one after another. What the camera does not offer at the moment is named afterwards.
    func apply(_ preset: CameraPreset) {
        guard let mode = info?.mode, preset.isPhoto == (mode == .photo), isIdle, !isRecording else { return }
        let keys = mode == .photo ? CameraPreset.photoKeys : CameraPreset.videoKeys
        applySettings { camera in
            for name in keys {
                guard let value = preset.values[name] else { continue }
                // Read again each time, because the last value may have changed what is possible.
                let current = try await camera.settings()
                guard self.isCurrent(camera) else { return }
                self.update(current)
                guard let setting = self.settings.first(where: { $0.key.rawValue == name }), setting.value != value, !setting.isReadOnly, setting.choices.contains(value) else { continue }
                // The new choice counts, not the one from before a burst.
                if setting.key == .driveMode { self.originalDriveMode = nil }
                do {
                    if try await camera.set(setting.key, to: value).value != value { try await self.settle(setting.key, at: value, on: camera) }
                } catch let error as CameraError where !error.isConnectionLost && error != .notConnected {}
            }
            var current = try await camera.settings()
            guard self.isCurrent(camera) else { return }
            self.update(current)
            // Some cameras confirm a change only after a while.
            if !self.missing(from: preset, keys).isEmpty, self.connection == .usbPhoto {
                try await Task.sleep(for: Self.confirmationTime)
                current = try await camera.settings()
                guard self.isCurrent(camera) else { return }
                self.update(current)
            }
            // A mode in which the camera chooses a value itself cannot miss it. Only if the mode did not arrive either, everything after it counts.
            let isModeThere = !self.missing(from: preset, keys).contains { $0.key == .exposureMode }
            let names = self.missing(from: preset, keys).filter { !$0.isReadOnly || !isModeThere }.map(\.label)
            self.status = names.isEmpty ? "Preset “\(preset.name)” is set" : "Preset “\(preset.name)” is set, except for \(names.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))"
        }
    }
}
