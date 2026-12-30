import CameraCore
import Foundation
import os
import Testing
@testable import USBLink

/// Other brands come along, the R5 C comes first. Most of this file is about the second half of that sentence.
struct BrandTests {
    private final class Bus: HelperTransport, @unchecked Sendable {
        private let log = OSAllocatedUnfairLock(initialState: [HelperRequest]())
        private let answer: @Sendable (HelperRequest) -> HelperReply
        init(_ answer: @escaping @Sendable (HelperRequest) -> HelperReply) { self.answer = answer }
        var requests: [HelperRequest] { log.withLock { $0 } }
        func send(_ request: HelperRequest, timeout: Duration) async throws -> (reply: HelperReply, payload: Data) {
            log.withLock { $0.append(request) }
            return (answer(request), Data())
        }
        func finish() async {}
    }

    private static func item(_ name: String, _ value: String, _ choices: [String] = [], isReadOnly: Bool = false) -> HelperSetting { HelperSetting(name: name, label: name, value: value, choices: choices, isReadOnly: isReadOnly) }

    /// A bus with cameras in this order. Every one of them offers what an R5 C offers.
    private static func bus(_ models: [String], settings: [HelperSetting] = [item("iso", "400", ["400", "800"])], features: Set<HelperFeature> = [.focusDrive, .release, .bulb, .focusFrames, .touchFocus, .preview]) -> Bus {
        Bus { request in
            switch request {
            case .detect: .cameras(models.enumerated().map { HelperCamera(model: $1, port: "usb:\($0)") })
            case .settings: .settings(settings, features: features)
            case .set(let name, let value): .setting(item(name, value))
            default: .done
            }
        }
    }

    // MARK: - The R5 C first

    /// Whatever else is on the bus, and in whatever order.
    @Test func theR5CIsAlwaysChosen() async throws {
        let others = ["Nikon Z6", "Sony Alpha-A7 IV (PC Control)", "Sony ILCE-7M5 (MTP mode)", "Fuji Fujifilm X-T3", "Canon EOS R5", "Canon EOS R50 V"]
        for place in 0...others.count {
            var models = others
            models.insert("Canon EOS R5 C", at: place)
            for order in [models, models.reversed()] {
                let bus = Self.bus(order), info = try await USBCamera { bus }.connect()
                #expect(info.model == "Canon EOS R5 C")
                #expect(bus.requests.contains { if case .open(let camera) = $0 { camera.model == "Canon EOS R5 C" } else { false } })
            }
        }
        // Without one, another EOS comes before other brands, and the first stays the first.
        #expect(try await USBCamera { Self.bus(others) }.connect().model == "Canon EOS R5")
        #expect(try await USBCamera { Self.bus(["Nikon Z6", "Fuji Fujifilm X-T3"]) }.connect().model == "Nikon Z6")
    }

    /// Everything the camera offers arrives, nothing is translated, and every command goes out as the app gave it.
    @Test func nothingIsTakenFromTheR5C() async throws {
        let raw = [Self.item("autoexposuremode", "Manual", ["Manual", "AV", "TV"]), Self.item("shutterspeed", "1/125", ["bulb", "30", "0.4", "1/125"]), Self.item("aperture", "5.6", ["2.8", "5.6"]), Self.item("iso", "Auto", ["Auto", "400"]), Self.item("meteringmode", "Spot", ["Spot", "Evaluative"]), Self.item("imageformat", "RAW", ["RAW", "L"])]
        var dialect = BrandDialect(brand: .canon)
        #expect(dialect.settings(raw) == raw && raw.allSatisfy { dialect.setting($0) == $0 })
        let bus = Self.bus(["Canon EOS R5 C"], settings: raw), camera = USBCamera { bus }, info = try await camera.connect()
        #expect(info.capabilities.isSuperset(of: [.settings, .stillCapture, .liveView, .fileTransfer, .focusDrive, .burst, .bulb, .focusFrames, .touchFocus]))
        let settings = try await camera.settings()
        for (key, value) in [(SettingKey.exposureMode, "AV"), (.shutterSpeed, "0.4"), (.aperture, "2.8"), (.iso, "Auto")] {
            #expect(settings.first { $0.key == key }?.isReadOnly == false, "\(key.rawValue)")
            _ = try await camera.set(key, to: value)
            #expect(bus.requests.last == .set(name: key.rawValue, value: value))
        }
        #expect(settings.first { $0.key == .shutterSpeed }?.choices.contains { $0.lowercased() == "bulb" } == true)
    }

    // MARK: - The others

    @Test func brandsAreRecognizedByTheNameOfTheDriver() {
        #expect(CameraBrand(model: "Canon EOS R5 C") == .canon && CameraBrand(model: "Nikon Z6") == .nikon && CameraBrand(model: "Sony Alpha-A7 IV (PC Control)") == .sony && CameraBrand(model: "Fuji Fujifilm X-T3") == .fujifilm)
        for other in ["Canon PowerShot G5 X", "Mass Storage Camera", "Panasonic DC-GH5", "USB PTP Class Camera", ""] { #expect(CameraBrand(model: other) == nil, "\(other)") }
        #expect(CameraBrand.sony.displayName("Sony Alpha-A7 IV (PC Control)") == "Sony Alpha-A7 IV" && CameraBrand.fujifilm.displayName("Fuji Fujifilm X-T3") == "Fujifilm X-T3")
        #expect(!CameraBrand.canon.isExperimental && CameraBrand.allCases.filter(\.isExperimental).count == 3)
    }

    /// Whatever the driver claims, the app only offers what it can do there.
    @Test func otherBrandsGetTheBasicsOnly() async throws {
        #expect(try await USBCamera { Self.bus(["Nikon Z6"]) }.connect().capabilities == [.settings, .stillCapture, .fileTransfer, .liveView])
        #expect(try await USBCamera { Self.bus(["Nikon D90"], features: []) }.connect().capabilities == [.settings, .stillCapture, .fileTransfer])
    }

    @Test func aCardReaderIsExplained() async {
        do {
            _ = try await USBCamera { Self.bus(["Sony ILCE-7M5 (MTP mode)"]) }.connect()
            Issue.record("connected")
        } catch {
            // The R5 C may be asleep next to it, so what helps with that comes first.
            #expect(error.localizedDescription.hasPrefix(CameraError.notFound.localizedDescription) && error.localizedDescription.contains("card reader") && error.localizedDescription.contains("PC Remote"))
        }
        #expect(CameraError.notFound.localizedDescription == "No Canon EOS camera found. Check that it is switched on, that its PIN has been entered, and that the cable carries data.")
    }

    @Test func valuesGoThereAndBack() async throws {
        let bus = Self.bus(["Nikon Z6"], settings: [
            Self.item("expprogram", "A", ["M", "P", "A", "S"]), Self.item("f-number", "f/5.6", ["f/2.8", "f/5.6", "f/0"]), Self.item("shutterspeed", "0.0080s", ["0.0080s"]),
            Self.item("shutterspeed2", "1/125", ["1/4000", "1/125", "10/16", "13/10", "30", "Bulb", "Time"]), Self.item("iso", "Auto ISO", ["Auto ISO", "400"]), Self.item("d10a", "7", ["7", "8"]),
        ]), camera = USBCamera { bus }
        _ = try await camera.connect()
        let settings = try await camera.settings()
        func setting(_ key: SettingKey) -> CameraSetting? { settings.first { $0.key == key } }
        #expect(ExposureMode(setting(.exposureMode)?.value) == .aperturePriority && setting(.exposureMode)?.isReadOnly == true)
        #expect(setting(.aperture)?.value == "5.6" && setting(.aperture)?.choices == ["2.8", "5.6"] && setting(.iso)?.value == "Auto")
        #expect(setting(.shutterSpeed)?.choices == ["30", "1.3", "0.6", "1/125", "1/4000"])
        #expect(!settings.contains { $0.key.rawValue == "d10a" })
        for (key, value, name, native) in [(SettingKey.shutterSpeed, "0.6", "shutterspeed2", "10/16"), (.aperture, "2.8", "f-number", "f/2.8"), (.iso, "Auto", "iso", "Auto ISO")] {
            #expect(try await camera.set(key, to: value).value == value)
            #expect(bus.requests.last == .set(name: name, value: native))
        }
    }

    // MARK: - The waiting folder

    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests/\(UUID().uuidString)", directoryHint: .isDirectory) }

    /// Nothing is ever overwritten, unfinished photos are not offered, and what is gone is said.
    @Test func theWaitingFolderKeepsEverything() async throws {
        let room = folder(), names = try (0..<3).map { number in
            let place = try WaitingRoom.place(for: "DSC00001.ARW", in: room)
            try Data([UInt8(number)]).write(to: place)
            return place.lastPathComponent
        }
        try Data().write(to: room.appending(path: "DSC00002.ARW.part"))
        #expect(names == ["DSC00001.ARW", "DSC00001-2.ARW", "DSC00001-3.ARW"] && Set(WaitingRoom.files(in: room).map(\.lastPathComponent)) == Set(names))
        #expect(WaitingRoom.files(in: folder()).isEmpty)
        // The camera is not asked for a photo that is here.
        let bus = Self.bus(["Sony Alpha-A7 IV (PC Control)"]), camera = USBCamera { bus }, path = room.appending(path: names[1]).path, target = room.appending(path: "copy.ARW")
        _ = try await camera.connect()
        let count = bus.requests.count, file = CapturedFile(folder: "/", name: names[1], localPath: path)
        try await camera.download(file, to: target)
        #expect(try Data(contentsOf: target) == Data([1]) && !FileManager.default.fileExists(atPath: path) && bus.requests.count == count)
        await #expect(throws: CameraError.self) { try await camera.download(file, to: room.appending(path: "again.ARW")) }
    }
}
