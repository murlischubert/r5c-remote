import CameraCore
import CGPhoto2
import Foundation
import USBLink

/// Executes helper requests with libgphoto2. Runs in the helper process only, one request at a time.
public final class GPhotoSession {
    private let context = gp_context_new()
    private var camera: UnsafeMutablePointer<Camera>?
    private var savesToCard = false
    private var viewfinderIsOn = false
    /// Set while the release is held down.
    /// `isCertain` is false if nobody knows whether anything is pressed. Then a camera that refuses to let go has nothing to let go of.
    var held: (hold: HelperHold, usesButton: Bool, deadline: ContinuousClock.Instant, isCertain: Bool)?
    /// Files the camera has announced, but that no reply has contained yet.
    private var unreported: [CapturedFile] = []
    /// Names of the latest photos that replies have contained, and when.
    private var reported: [(stem: String, time: ContinuousClock.Instant)] = []
    /// What libgphoto2 has said about errors since the last photo was begun.
    private var messages: [String] = []
    /// What libgphoto2 has written into its error log while it took the photo. Some errors have no message, and only the log tells where they come from.
    private var log: [String] = []
    /// Announcements whose details the camera was too busy to give.
    private var missed = 0
    /// How many files one photo had with each image format, and how often in a row there were fewer.
    private var filesPerPhoto: [String: (count: Int, fewer: Int)] = [:]
    /// Whether the camera takes photos without focusing, once that is known.
    private var canKeepFocus: Bool?
    /// Whether libgphoto2 can leave out the autofocus itself when it takes a photo. Never for the EOS M, which it always lets focus.
    private var hasFocusSwitch = false
    /// The switch could not be turned back on after a photo, so that has to happen before the next one that should focus.
    private var isFocusOff = false
    private var hasFocusFrames = false
    private var focusFramesRead: ContinuousClock.Instant?
    private var brand = CameraBrand.canon
    private var hasPreview = true
    private let waitingRoom: URL
    /// Photos of this session that the camera gave no name.
    private var unnamed = 0

    public init(waitingRoom: URL = WaitingRoom.standard) {
        self.waitingRoom = waitingRoom
        // The number of an error does not tell whether the shutter has opened. The text does.
        gp_context_set_error_func(context, { _, text, data in
            guard let text, let data else { return }
            Unmanaged<GPhotoSession>.fromOpaque(data).takeUnretainedValue().messages.append(String(cString: text))
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit { gp_context_unref(context) }

    /// When the release has to be let go, `nil` if it is not held down.
    public var releaseDeadline: ContinuousClock.Instant? { held?.deadline }

    /// Lets go if nobody has asked for it in time, or if letting go has failed before.
    public func releaseOverdue(within budget: Duration = .seconds(5)) {
        if let held, held.deadline <= .now { try? release(within: budget) }
    }

    public func handle(_ request: HelperRequest) -> (reply: HelperReply, payload: Data) {
        // Short, because other requests have their own time limits in the app.
        releaseOverdue(within: .seconds(1))
        do {
            switch request {
            case .detect: return (.cameras(try detect()), Data())
            case .open(let target): try open(target)
            case .settings: return (try readSettings(), Data())
            case .set(let name, let value): return (.setting(try set(name, to: value)), Data())
            case .capture(let focus): return (files(try capture(focus)), Data())
            case .press(let hold, let limit):
                try press(hold, limit: .seconds(limit))
                defer { unreported = [] }
                return (files(unreported), Data())
            case .release: try release()
            case .newFiles(let limit): return (files(try newFiles(within: .seconds(limit))), Data())
            case .download(let file, let path): try download(file, to: path)
            case .focus(let move): try driveFocus(move)
            case .touchFocus(let x, let y): try touchFocus(x: x, y: y)
            case .preview:
                let picture = try preview()
                return (.picture(focus: focusFrames()), picture)
            }
            return (.done, Data())
        } catch let error as GPhotoError {
            return (Self.reply(for: error.code), Data())
        } catch {
            return (.failure(error.localizedDescription), Data())
        }
    }

    private func files(_ files: [CapturedFile]) -> HelperReply {
        defer { missed = 0 }
        reported = Array((reported + files.map { ($0.stem, .now) }).suffix(400))
        return .files(files, missed: missed)
    }

    public func close() {
        guard let camera else { return }
        try? release()
        gp_camera_exit(camera, context)
        gp_camera_free(camera)
        self.camera = nil
        savesToCard = false
        viewfinderIsOn = false
        held = nil
        unreported = []
        reported = []
        missed = 0
        filesPerPhoto = [:]
        canKeepFocus = nil
        (hasFocusSwitch, isFocusOff, hasFocusFrames, focusFramesRead) = (false, false, false, nil)
    }

    static func reply(for code: Int32) -> HelperReply {
        switch code {
        case GP_ERROR_IO_USB_CLAIM, GP_ERROR_IO_LOCK: .inUse
        case GP_ERROR_IO, GP_ERROR_IO_READ, GP_ERROR_IO_WRITE, GP_ERROR_IO_USB_FIND: .lost
        case GP_ERROR_CAMERA_BUSY: .busy
        default: .failure(String(cString: gp_result_as_string(code)))
        }
    }

    // MARK: - Requests

    private func detect() throws -> [HelperCamera] {
        var list: OpaquePointer?
        try check(gp_list_new(&list))
        defer { gp_list_free(list) }
        try check(gp_camera_autodetect(list, context))
        return try (0..<check(gp_list_count(list))).map { index in
            var model: UnsafePointer<CChar>?, port: UnsafePointer<CChar>?
            try check(gp_list_get_name(list, index, &model))
            try check(gp_list_get_value(list, index, &port))
            return HelperCamera(model: model.map { String(cString: $0) } ?? "", port: port.map { String(cString: $0) } ?? "")
        }
    }

    private func open(_ target: HelperCamera) throws {
        close()
        var models: OpaquePointer?, ports: OpaquePointer?, new: UnsafeMutablePointer<Camera>?
        try check(gp_abilities_list_new(&models))
        defer { gp_abilities_list_free(models) }
        try check(gp_abilities_list_load(models, context))
        var abilities = CameraAbilities()
        try check(gp_abilities_list_get_abilities(models, check(gp_abilities_list_lookup_model(models, target.model)), &abilities))
        brand = CameraBrand(model: target.model) ?? .canon
        hasPreview = abilities.operations.rawValue & GP_OPERATION_CAPTURE_PREVIEW.rawValue != 0
        if brand.isExperimental, abilities.operations.rawValue & GP_OPERATION_CAPTURE_IMAGE.rawValue == 0 {
            throw CameraError.deviceFailure("The camera driver can only read files from \(brand.displayName(target.model)), and cannot release it.")
        }
        try check(gp_port_info_list_new(&ports))
        defer { gp_port_info_list_free(ports) }
        try check(gp_port_info_list_load(ports))
        var port: GPPortInfo?
        try check(gp_port_info_list_get_info(ports, check(gp_port_info_list_lookup_path(ports, target.port)), &port))
        try check(gp_camera_new(&new))
        do {
            try check(gp_camera_set_abilities(new, abilities))
            try check(gp_camera_set_port_info(new, port))
            try check(gp_camera_init(new, context))
        } catch {
            gp_camera_free(new)
            throw error
        }
        camera = new
        if brand.isExperimental {
            keepOnCard()
            // Without an answer in its file, the driver says that the autofocus is on, and releases a Nikon without it.
            if brand == .nikon { try? write(Self.focusSwitch, "On") }
            return
        }
        // libgphoto2 2.5.31 to 2.5.34 lock the mode dial of some bodies, and others then ignore all dials (issue 1210). Later ones do not, and this does no harm.
        try? write("disablemodedial", "Off")
        // libgphoto2 remembers this switch in a file, so an app that was ended in the middle of a photo would leave it off.
        hasFocusSwitch = !target.model.hasPrefix("Canon EOS M") && (try? read(Self.button)) != nil && (try? write(Self.focusSwitch, "On")) != nil
        // Right away, because the first photo may be taken with the button on the camera.
        try saveToCard()
    }

    private func readSettings() throws -> HelperReply {
        var root: OpaquePointer?
        try check(gp_camera_get_config(try opened(), &root, context))
        guard let root else { throw GPhotoError(code: GP_ERROR) }
        defer { gp_widget_free(root) }
        if brand.isExperimental { return .settings(try Widgets.settings(in: root), features: hasPreview ? [.preview] : []) }
        let features: [(String, HelperFeature)] = [("manualfocusdrive", .focusDrive), (Self.button, .release), ("bulb", .bulb), (Self.frames, .focusFrames), (Self.touch, .touchFocus)]
        let offered = Set(features.filter { Widgets.contains($0.0, in: root) }.map(\.1))
        hasFocusFrames = offered.contains(.focusFrames)
        return .settings(try Widgets.settings(in: root), features: offered)
    }

    private func set(_ name: String, to value: String) throws -> HelperSetting {
        try whileBusy { try write(name, value) }
        // The camera confirms changes with a delay, so give it up to a second.
        var current = try read(name)
        for _ in 0..<10 where current.value != value {
            usleep(100_000)
            // For a Sony, the driver would answer with what it has remembered for up to two seconds. Looking for news makes it ask the camera again.
            if brand == .sony { try keepAnnounced() }
            current = try read(name)
        }
        return current
    }

    /// Without this, libgphoto2 may keep the photo in the camera's memory, where it would be lost.
    private func saveToCard() throws {
        guard !savesToCard else { return }
        let target = try read("capturetarget")
        guard let card = target.choices.first(where: { $0.localizedCaseInsensitiveContains("card") }) else { throw GPhotoError(code: GP_ERROR_NOT_SUPPORTED) }
        if target.value != card { try write("capturetarget", card) }
        savesToCard = true
    }

    // MARK: - Other brands

    /// A Nikon can save to its card, and a Sony to its card and hand the photo over as well. If the camera has no such choice, its own menu decides.
    private func keepOnCard() {
        guard let target = try? read("capturetarget"), let card = target.choices.first(where: { $0.lowercased() == "card+sdram" }) ?? target.choices.first(where: { $0.localizedCaseInsensitiveContains("card") }) else { return }
        if target.value != card { try? write("capturetarget", card) }
    }

    /// One release, whatever comes of it. The drivers of these brands say less about what went wrong, so nothing is ever tried again.
    private func takeOnce(_ focus: HelperFocus) throws -> CapturedFile {
        if brand.handsOverPhotos, !WaitingRoom.hasSpace(in: waitingRoom) {
            throw CameraError.deviceFailure("The disk of this Mac is almost full. This camera hands its photos over to the Mac, so the app did not release. Make some space first.")
        }
        // Only the driver of Nikon can leave the focus alone. The others focus as the camera and the lens are set.
        let isFocusKept = focus == .keep && brand == .nikon && (try? write(Self.focusSwitch, "Off")) != nil
        defer { if isFocusKept { try? write(Self.focusSwitch, "On") } }
        try keepAnnounced()
        messages = []
        var path = CameraFilePath()
        let camera = try opened(), code = logging { gp_camera_capture(camera, GP_CAPTURE_IMAGE, &path, context) }
        if code >= 0 { return settled(Self.file(path)) }
        if Self.reply(for: code) == .lost { throw GPhotoError(code: code) }
        let said = (messages + log).joined(separator: " ").lowercased()
        if said.contains("auto-focus") || said.contains("no focus") || said.contains("out of focus") {
            throw CameraError.deviceFailure("The camera has handed over no photo, probably because it could not focus. Aim at something with more contrast, or switch the lens to manual focus. The app did not release a second time.")
        }
        if code == GP_ERROR_NOT_SUPPORTED { throw CameraError.deviceFailure("The camera does not let itself be released over USB at the moment. \(brand.usbHint)") }
        throw CameraError.deviceFailure("The camera has handed over no photo: \(messages.last ?? String(cString: gp_result_as_string(code))). The app did not release a second time.")
    }

    /// Saves a photo that is only in the memory of the camera, before anything else can push it out. The driver itself only keeps the last two.
    /// If that fails, the photo is still named, so that the app can try to copy it to another disk, and says it if that fails too.
    private func settled(_ file: CapturedFile) -> CapturedFile {
        guard brand.isExperimental, brand.handsOverPhotos || file.name.hasPrefix("capt") else { return file }
        guard let place = try? WaitingRoom.place(for: title(of: file), in: waitingRoom) else { return CapturedFile(folder: file.folder, name: file.name, isHandedOver: true) }
        let partial = place.appendingPathExtension("part").path(percentEncoded: false)
        // Twice, because there is no second chance later.
        for _ in 0..<2 {
            unlink(partial)
            if (try? download(file, to: partial)) != nil, (try? FileManager.default.moveItem(at: URL(filePath: partial), to: place)) != nil {
                return CapturedFile(folder: file.folder, name: place.lastPathComponent, localPath: place.path(percentEncoded: false))
            }
        }
        unlink(partial)
        return CapturedFile(folder: file.folder, name: file.name, isHandedOver: true)
    }

    /// The name of the camera if it has said one, and otherwise the time. “capt0001” is only a number of the driver.
    private func title(of file: CapturedFile) -> String {
        if file.name.hasPrefix("capt_") { return String(file.name.dropFirst(5)) }
        guard file.name.hasPrefix("capt") else { return file.name }
        unnamed += 1
        let time = Date().formatted(Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        return "\(brand.rawValue)_\(time)_\(unnamed).\((file.name as NSString).pathExtension)"
    }

    private static func isRAW(_ file: CapturedFile) -> Bool { ["nef", "nrw", "arw", "raf"].contains((file.name as NSString).pathExtension.lowercased()) }

    // MARK: - Photos

    private func capture(_ focus: HelperFocus) throws -> [CapturedFile] {
        if brand.isExperimental {
            guard focus != .lock else { throw CameraError.deviceFailure("Focus series need a Canon EOS so far.") }
            let first = try takeOnce(focus)
            return try [first] + companions(of: first)
        }
        try release()
        try saveToCard()
        try keepAnnounced()
        // A copy, because the camera is asked many things while it is decided, and all of that belongs to this object too.
        var known = canKeepFocus
        defer { canKeepFocus = known }
        func usual() throws -> CapturedFile {
            if isFocusOff, focus == .usual {
                try write(Self.focusSwitch, "On")
                isFocusOff = false
            }
            do { return try takePhoto() } catch is Unfocused {
                throw CameraError.deviceFailure("The camera could not focus, so it took no photo. Aim at something with more contrast, or switch the lens to MF.")
            }
        }
        func withoutFocusing() throws -> CapturedFile? {
            try write(Self.focusSwitch, "Off")
            isFocusOff = true
            defer { if (try? write(Self.focusSwitch, "On")) != nil { isFocusOff = false } }
            do { return try takePhoto() } catch is Unfocused {
                // This body reports on its focus although it was told not to focus, and libgphoto2 stops then. The button does not ask.
                hasFocusSwitch = false
                return nil
            }
        }
        let first = try Self.release(focus, keepsFocus: &known, withoutFocusing: hasFocusSwitch ? withoutFocusing : nil, button: captureWithButton, usual: usual)
        return try [first] + companions(of: first)
    }

    /// libgphoto2 has not found the focus, and has not pressed the release for that reason.
    private struct Unfocused: Error {}

    /// What an error means for the shutter.
    enum Shutter: Equatable {
        /// Certainly closed. The camera did not take the release, so asking again cannot make a second photo.
        case closed
        /// Certainly closed, because the camera has not found the focus.
        case unfocused
        /// It may have opened.
        case unknown
    }

    /// Reads the messages of `camera_trigger_canon_eos_capture` in libgphoto2, which presses half, then fully, and then lets go in two steps.
    static func shutter(after code: Int32, messages: [String], log: [String]) -> Shutter {
        func says(_ text: String) -> Bool { messages.contains { $0.contains(text) } }
        // Letting go comes after the full press, and events are read before and after it.
        if says("Release failed") || says("Get Changes failed") { return .unknown }
        if says("Auto-Focus failed") || says("Perhaps no focus") { return .unfocused }
        if says("Half-Press failed") || says("Full-Press failed") || says("failed to release") || says("Capture failed (0x2019") { return .closed }
        // Without a message, the camera was busy either before anything was pressed or while libgphoto2 waited for the photo, when it sends a sign of life every ten seconds.
        // Only in the first case the error comes out of the function that presses.
        return code == GP_ERROR_CAMERA_BUSY && messages.isEmpty && log.contains { $0.contains("camera_trigger_canon_eos_capture (") } ? .closed : .unknown
    }

    /// Calls libgphoto2 and listens to its error log meanwhile.
    private func logging(_ action: () throws -> Int32) rethrows -> Int32 {
        log = []
        let id = gp_log_add_func(GP_LOG_ERROR, { _, _, text, data in
            guard let text, let data else { return }
            Unmanaged<GPhotoSession>.fromOpaque(data).takeUnretainedValue().log.append(String(cString: text))
        }, Unmanaged.passUnretained(self).toOpaque())
        defer { gp_log_remove_func(id) }
        return try action()
    }

    /// Releases once and returns the first file of the new photo. Only tries again while the shutter is certainly closed.
    private func takePhoto() throws -> CapturedFile {
        let end = ContinuousClock.now + .seconds(5)
        while true {
            // libgphoto2 forgets all announcements before it takes a photo, also those that came while it was busy.
            try keepAnnounced()
            messages = []
            var path = CameraFilePath()
            let camera = try opened(), code = logging { gp_camera_capture(camera, GP_CAPTURE_IMAGE, &path, context) }
            if code >= 0 {
                let file = Self.file(path)
                guard isLate(file) else { return file }
                unreported.append(file)
                return try announcedPhoto()
            }
            if Self.reply(for: code) == .lost { throw GPhotoError(code: code) }
            switch Self.shutter(after: code, messages: messages, log: log) {
            case .unfocused: throw Unfocused()
            case .closed:
                if code != GP_ERROR_CAMERA_BUSY, let message = messages.last { throw CameraError.deviceFailure("The camera took no photo: \(message)") }
                guard code == GP_ERROR_CAMERA_BUSY, .now < end else { throw GPhotoError(code: code) }
                usleep(50_000)
            case .unknown:
                // If letting go has failed, the release may still be pressed. It is let go now, or as soon as the camera reacts again.
                if messages.contains(where: { $0.contains("Release failed") || $0.contains("Get Changes failed") }) {
                    held = (.burst, true, .now, false)
                    try? release()
                }
                // libgphoto2 has waited for the photo itself already, for 90 seconds.
                if code == GP_ERROR, messages.isEmpty { throw Self.silence }
                return try announcedPhoto()
            }
        }
    }

    private static let silence = CameraError.deviceFailure("The camera did not announce a photo. It may be on the card. The app did not release a second time.")

    /// A second file of an earlier photo, or one the camera has announced late. After a while, the same name can be another photo, because cards get formatted.
    private func isLate(_ file: CapturedFile) -> Bool { unreported.contains { $0.stem == file.stem } || reported.contains { $0.stem == file.stem && .now - $0.time < .seconds(60) } }

    /// How long the camera may need until it announces a photo. Removing the noise of a long exposure takes as long as the exposure itself.
    /// In automatic modes, the camera does not name the speed.
    private var patience: Duration { .seconds(2 * ((try? read("shutterspeed")).flatMap { ShutterSpeed.seconds($0.value) } ?? 30) + 15) }

    private func announcedPhoto() throws -> CapturedFile {
        let deadline = ContinuousClock.now + patience
        while let file = try nextFile(until: deadline) { if isLate(file) { unreported.append(file) } else { return file } }
        throw Self.silence
    }

    /// Takes one photo with one of the ways to release, and never with two. That is all this function decides, so that a test can count.
    /// `withoutFocusing` returns `nil` if the shutter has certainly not opened.
    static func release(_ focus: HelperFocus, keepsFocus: inout Bool?, withoutFocusing: (() throws -> CapturedFile?)?, button: () throws -> ButtonResult, usual: () throws -> CapturedFile) throws -> CapturedFile {
        if focus != .usual, let withoutFocusing, let file = try withoutFocusing() { return file }
        if focus != .usual, keepsFocus != false {
            let result = try button()
            keepsFocus = Self.keepsFocus(after: result, before: keepsFocus)
            switch result {
            case .photo(let file): return file
            // The shutter may have opened, so releasing again could make two photos out of one.
            case .silence: throw silence
            // The camera did not take the button, so the shutter is certainly closed.
            case .refused: break
            }
        }
        guard focus != .lock else {
            throw CameraError.deviceFailure("The camera does not take photos without focusing first, which would spoil the series. Use Focus Bracketing in the Camera tool instead, if your camera lists it.")
        }
        return try usual()
    }

    /// What came of pressing the release without autofocus.
    enum ButtonResult: Equatable {
        case photo(CapturedFile)
        /// The camera does not know this button or does not take it, so the shutter has certainly not opened.
        case refused
        /// Pressed, but no photo was announced. `isGarbled`: the camera said something that could not be read, so it has probably taken one.
        case silence(isGarbled: Bool)
    }

    /// Whether the next photo should try the button again. A camera that has done it once can do it.
    static func keepsFocus(after result: ButtonResult, before: Bool?) -> Bool? {
        switch result {
        case .photo: true
        case .refused: before ?? false
        case .silence(let isGarbled): before ?? (isGarbled ? nil : false)
        }
    }

    /// Presses the release without autofocus.
    private func captureWithButton() throws -> ButtonResult {
        guard try buttonChoice(["Press Full MF"]) != nil else { return .refused }
        let missedBefore = missed
        do { try press(.burst, choices: ["Press Full MF"], limit: .seconds(10)) } catch let error as GPhotoError where error.code == GP_ERROR_NOT_SUPPORTED || error.code == GP_ERROR_BAD_PARAMETERS { return .refused }
        try release()
        let deadline = ContinuousClock.now + patience
        while let file = try nextFile(until: deadline) { if isLate(file) { unreported.append(file) } else { return .photo(file) } }
        return .silence(isGarbled: missed > missedBefore)
    }

    /// RAW+JPEG and recording to both cards announce their other files shortly after the first one.
    private func companions(of first: CapturedFile) throws -> [CapturedFile] {
        let format = (brand.isExperimental ? ["imagequality", "imageformat"] : ["imageformat", "imageformatsd", "imageformatcf"]).compactMap { try? read($0).value }.joined(separator: " / ")
        // libgphoto2 does not know the names of all formats, so the photo before tells how many files to expect.
        let known = filesPerPhoto[format], expected = known?.count ?? (format.contains("+") ? 2 : nil)
        let deadline = ContinuousClock.now + .seconds(4)
        var files: [CapturedFile] = []
        while files.count + 1 < expected ?? .max, let file = try nextFile(until: min(deadline, .now + (expected == nil ? .seconds(2) : .seconds(4)))) {
            guard file != first, !files.contains(file) else { continue }
            // Another name is another photo, as with continuous shooting.
            if file.stem == first.stem { files.append(file) } else if first.localPath != nil, file.localPath != nil, files.isEmpty, Self.isRAW(file) != Self.isRAW(first) {
                // The second half of RAW+JPEG, which the camera has handed over without saying what it belongs to.
                files.append(CapturedFile(folder: file.folder, name: "\(first.stem).\((file.name as NSString).pathExtension)", localPath: file.localPath))
            } else { unreported.append(file) }
        }
        // One late file is no reason to expect fewer from now on, but three in a row mean that the camera is set differently.
        let count = files.count + 1, fewer = count < known?.count ?? 0 ? (known?.fewer ?? 0) + 1 : 0
        filesPerPhoto[format] = fewer == 0 || fewer == 3 ? (count, 0) : (known?.count ?? count, fewer)
        return files
    }

    // MARK: - Holding the release

    private static let button = "eosremoterelease"
    private static let focusSwitch = "autofocus", frames = "eosafframes", touch = "eostouchafposition"
    private static let letGo = ["Release", "Release Full"]

    /// Names of libgphoto2 2.5.34, then those of earlier versions.
    private func buttonChoice(_ names: [String]) throws -> String? {
        var choices: [String] = []
        do { try whileBusy { choices = try read(Self.button).choices } } catch let error as GPhotoError where error.code == GP_ERROR_CAMERA_BUSY {
            // Still busy after waiting: that says nothing about the button, so it must not be taken for a camera without one.
            throw error
        } catch { return nil }
        return names.first(where: choices.contains)
    }

    private func press(_ hold: HelperHold, limit: Duration) throws {
        guard !brand.isExperimental else { throw GPhotoError(code: GP_ERROR_NOT_SUPPORTED) }
        try release()
        try saveToCard()
        try keepAnnounced()
        try press(hold, choices: hold == .bulb ? ["Press Full MF", "Press Full"] : ["Press Full AF", "Press Full"], limit: limit)
    }

    private func press(_ hold: HelperHold, choices: [String], limit: Duration) throws {
        // Noted first: a press that fails half way has to be taken back too.
        held = (hold, hold == .burst, .now + limit, true)
        do {
            if hold == .bulb {
                do { return try whileBusy { try write("bulb", "On") } } catch let error as GPhotoError where Self.reply(for: error.code) != .lost {
                    // Some bodies only open the shutter with the button.
                    held?.usesButton = true
                }
            }
            guard let press = try buttonChoice(choices) else { throw GPhotoError(code: GP_ERROR_NOT_SUPPORTED) }
            try whileBusy { try write(Self.button, press) }
        } catch {
            try? release()
            throw error
        }
    }

    /// A release that stays down would fill the card, so failing is never the end: the release stays noted,
    /// and the helper tries again every second until it works or the connection is gone.
    private func release(within budget: Duration = .seconds(8)) throws {
        guard let held else { return }
        let end = ContinuousClock.now + budget
        while true {
            do {
                try write(held.usesButton ? Self.button : "bulb", held.usesButton ? buttonChoice(Self.letGo) ?? "Release" : "Off")
                self.held = nil
                return
            } catch let error as GPhotoError {
                if Self.reply(for: error.code) == .lost {
                    self.held = nil
                    throw error
                }
                // Not busy, but refused: nothing was pressed after all.
                if !held.isCertain, error.code != GP_ERROR_CAMERA_BUSY {
                    self.held = nil
                    return
                }
                if .now >= end {
                    self.held?.deadline = .now + .seconds(1)
                    throw CameraError.deviceFailure("The camera does not react to letting go of the release. The app keeps trying. Switch the camera off if it does not stop.")
                }
                usleep(50_000)
            }
        }
    }

    /// Right after a photo, the camera may refuse a command for a moment.
    private func whileBusy(_ action: () throws -> Void) throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            do { return try action() } catch let error as GPhotoError where error.code == GP_ERROR_CAMERA_BUSY && .now < deadline { usleep(50_000) }
        }
    }

    // MARK: - Announced files

    private func newFiles(within limit: Duration) throws -> [CapturedFile] {
        var files = unreported
        unreported = []
        var deadline = files.isEmpty ? ContinuousClock.now + limit : .now
        while files.count < 100, let file = try nextFile(until: deadline) {
            if !files.contains(file) { files.append(file) }
            deadline = .now
        }
        return files
    }

    private func keepAnnounced() throws {
        while let file = try nextFile(until: .now) { if !unreported.contains(file) { unreported.append(file) } }
    }

    /// The next file the camera announces, `nil` if none does in time. Reads what is already waiting in any case.
    private func nextFile(until deadline: ContinuousClock.Instant) throws -> CapturedFile? {
        // Other announcements must not keep this going forever.
        let end = max(deadline, .now) + .milliseconds(500)
        while .now < end {
            let left = max(0, (deadline - .now) / .milliseconds(1))
            var type = GP_EVENT_UNKNOWN, data: UnsafeMutableRawPointer?
            let code = gp_camera_wait_for_event(try opened(), Int32(min(left, 300)), &type, &data, context)
            defer { free(data) }
            if code < 0 {
                if Self.reply(for: code) == .lost { throw GPhotoError(code: code) }
                // The announcement is used up, although the camera did not say more about the file.
                missed += 1
                usleep(20_000)
                continue
            }
            if type == GP_EVENT_FILE_ADDED, let data {
                let file = Self.file(data.load(as: CameraFilePath.self))
                guard brand.isExperimental else { return file }
                return settled(file)
            }
            if type == GP_EVENT_TIMEOUT, left == 0 { return nil }
        }
        return nil
    }

    /// The driver fetches larger files in pieces of this size.
    private static let blockSize: Int64 = 1_048_576

    private func download(_ file: CapturedFile, to path: String) throws {
        var info = CameraFileInfo()
        try check(gp_camera_file_get_info(try opened(), file.folder, file.name, &info, context))
        let size = info.file.fields.rawValue & GP_FILE_INFO_SIZE.rawValue == 0 ? 0 : Int64(clamping: info.file.size)
        let descriptor = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path]) }
        var target: OpaquePointer?
        do {
            // Takes over the descriptor and closes it.
            let code = gp_file_new_from_fd(&target, descriptor)
            if code < 0 { Darwin.close(descriptor) }
            try check(code)
            defer { gp_file_free(target) }
            try check(gp_camera_file_get(try opened(), file.folder, file.name, GP_FILE_TYPE_NORMAL, target, context))
            // For files in several pieces, the driver ignores failed writes and a camera that stops in the middle, and says that all is well.
            var written = stat()
            // Some network drives only say here that they have not saved it. Others do not know this question at all.
            let isSaved = fsync(descriptor) == 0 || ![EIO, ENOSPC, EDQUOT].contains(errno)
            guard isSaved, fstat(descriptor, &written) == 0, written.st_size > 0, size <= Self.blockSize || written.st_size >= size else {
                throw CameraError.deviceFailure("Only a part of \(file.name) arrived on this Mac, so it was not kept. The original is on the camera's card. Check the disk, and copy it again.")
            }
        } catch {
            unlink(path)
            throw error
        }
    }

    private static func file(_ path: CameraFilePath) -> CapturedFile {
        func text(_ value: some Any) -> String { withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        return CapturedFile(folder: text(path.folder), name: text(path.name))
    }

    private func driveFocus(_ move: String) throws {
        // Canon cameras normally accept focus moves only with live view running.
        if !viewfinderIsOn { viewfinderIsOn = (try? write("viewfinder", "On")) != nil }
        try whileBusy { try write("manualfocusdrive", move) }
    }

    /// The kind of touch that moves the focus point, as other programs send it to EOS R cameras. libgphoto2 only passes it on.
    private static let touchKind = 3

    /// The camera does this only while live view is running.
    private func touchFocus(x: Int, y: Int) throws {
        if !viewfinderIsOn { viewfinderIsOn = (try? write("viewfinder", "On")) != nil }
        try whileBusy { try write(Self.touch, "\(Self.touchKind),\(x),\(y)") }
        focusFramesRead = nil
    }

    /// The frames that came with the latest live picture. Each question costs a short exchange with the camera, so not every picture brings one.
    private func focusFrames() -> String? {
        guard hasFocusFrames, focusFramesRead.map({ .now - $0 > .milliseconds(120) }) ?? true else { return nil }
        focusFramesRead = .now
        return try? read(Self.frames).value
    }

    private func preview() throws -> Data {
        var file: OpaquePointer?
        try check(gp_file_new(&file))
        defer { gp_file_free(file) }
        try check(gp_camera_capture_preview(try opened(), file, context))
        var bytes: UnsafePointer<CChar>?, size: UInt = 0
        try check(gp_file_get_data_and_size(file, &bytes, &size))
        guard let bytes, size > 0 else { throw GPhotoError(code: GP_ERROR_CORRUPTED_DATA) }
        return Data(bytes: bytes, count: Int(size))
    }

    // MARK: - Internals

    private func opened() throws -> UnsafeMutablePointer<Camera> {
        guard let camera else { throw GPhotoError(code: GP_ERROR_MODEL_NOT_FOUND) }
        return camera
    }

    private func withWidget<Result>(_ name: String, _ body: (OpaquePointer) throws -> Result) throws -> Result {
        var widget: OpaquePointer?
        try check(gp_camera_get_single_config(try opened(), name, &widget, context))
        guard let widget else { throw GPhotoError(code: GP_ERROR) }
        defer { gp_widget_free(widget) }
        return try body(widget)
    }

    private func read(_ name: String) throws -> HelperSetting {
        try withWidget(name) { widget in
            guard let setting = try Widgets.setting(widget) else { throw GPhotoError(code: GP_ERROR_NOT_SUPPORTED) }
            return setting
        }
    }

    /// Takes the place of the camera in tests.
    var writer: ((_ name: String, _ value: String) throws -> Void)?

    private func write(_ name: String, _ value: String) throws {
        if let writer { return try writer(name, value) }
        try withWidget(name) { widget in
            try Widgets.write(value, to: widget)
            try check(gp_camera_set_single_config(try opened(), name, widget, context))
        }
    }
}
