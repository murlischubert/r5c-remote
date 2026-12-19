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

    public init() {}

    public func handle(_ request: HelperRequest) -> (reply: HelperReply, payload: Data) {
        do {
            switch request {
            case .detect: return (.cameras(try detect()), Data())
            case .open(let target): try open(target)
            case .settings: return (try readSettings(), Data())
            case .set(let name, let value): return (.setting(try set(name, to: value)), Data())
            case .capture: return (.files(try capture()), Data())
            case .download(let file, let path): try download(file, to: path)
            case .focus(let move): try driveFocus(move)
            case .preview: return (.picture, try preview())
            }
            return (.done, Data())
        } catch let error as GPhotoError {
            return (Self.reply(for: error.code), Data())
        } catch {
            return (.failure(error.localizedDescription), Data())
        }
    }

    public func close() {
        guard let camera else { return }
        gp_camera_exit(camera, context)
        gp_camera_free(camera)
        self.camera = nil
        savesToCard = false
        viewfinderIsOn = false
    }

    static func reply(for code: Int32) -> HelperReply {
        switch code {
        case GP_ERROR_IO_USB_CLAIM, GP_ERROR_IO_LOCK: .inUse
        case GP_ERROR_IO, GP_ERROR_IO_READ, GP_ERROR_IO_WRITE, GP_ERROR_IO_USB_FIND: .lost
        case GP_ERROR_CAMERA_BUSY: .failure("The camera is busy.")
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
        // Since 2.5.31, libgphoto2 locks the mode dial of some bodies, and others then ignore all dials (issue 1210).
        try? write("disablemodedial", "Off")
    }

    private func readSettings() throws -> HelperReply {
        var root: OpaquePointer?
        try check(gp_camera_get_config(try opened(), &root, context))
        guard let root else { throw GPhotoError(code: GP_ERROR) }
        defer { gp_widget_free(root) }
        return .settings(try Widgets.settings(in: root), canDriveFocus: Widgets.contains("manualfocusdrive", in: root))
    }

    private func set(_ name: String, to value: String) throws -> HelperSetting {
        try write(name, value)
        // The camera confirms changes with a delay, so give it up to a second.
        var current = try read(name)
        for _ in 0..<10 where current.value != value {
            usleep(100_000)
            current = try read(name)
        }
        return current
    }

    private func capture() throws -> [CapturedFile] {
        // Without this, libgphoto2 may keep the photo in the camera's memory, where it would be lost.
        if !savesToCard {
            let target = try read("capturetarget")
            guard let card = target.choices.first(where: { $0.localizedCaseInsensitiveContains("card") }) else { throw GPhotoError(code: GP_ERROR_NOT_SUPPORTED) }
            if target.value != card { try write("capturetarget", card) }
            savesToCard = true
        }
        var path = CameraFilePath()
        try check(gp_camera_capture(try opened(), GP_CAPTURE_IMAGE, &path, context))
        let first = Self.file(path)
        return [first] + additionalFiles(besides: first)
    }

    /// RAW+JPEG and recording to both cards announce their other files as events shortly after the first one.
    private func additionalFiles(besides first: CapturedFile) -> [CapturedFile] {
        var files: [CapturedFile] = []
        // “RAW + JPEG” and the like. The second file can take a while to be written.
        let expectsPair = ["imageformat", "imageformatsd", "imageformatcf"].contains { (try? read($0))?.value.contains("+") == true }
        let deadline = ContinuousClock.now + (expectsPair ? .seconds(4) : .milliseconds(1500))
        while let camera, ContinuousClock.now < deadline {
            var type = GP_EVENT_UNKNOWN, data: UnsafeMutableRawPointer?
            guard gp_camera_wait_for_event(camera, 300, &type, &data, context) >= 0 else { break }
            defer { free(data) }
            if type == GP_EVENT_TIMEOUT {
                if expectsPair && files.isEmpty { continue }
                break
            }
            if type == GP_EVENT_FILE_ADDED, let data {
                let file = Self.file(data.load(as: CameraFilePath.self))
                if file != first && !files.contains(file) { files.append(file) }
            }
        }
        return files
    }

    private func download(_ file: CapturedFile, to path: String) throws {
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
        try write("manualfocusdrive", move)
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

    private func write(_ name: String, _ value: String) throws {
        try withWidget(name) { widget in
            try Widgets.write(value, to: widget)
            try check(gp_camera_set_single_config(try opened(), name, widget, context))
        }
    }
}
