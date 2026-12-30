import AppKit
import CameraCore
import FilmScan
import Merging
import SwiftUI

/// Remembered between launches.
struct ExportSettings: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case originals = "Originals", jpeg = "JPEG" }
    var kind = Kind.originals
    /// Longest side in pixels, 0 for the full size.
    var pixels = 0
    var quality = 90.0
    var isPrivate = false

    static let sizes = [0, 6000, 4096, 2560, 2048, 1600, 1080]
}

struct ExportRequest: Identifiable, Equatable {
    let id = UUID()
    let shots: Set<UUID>
}

/// Some files could not be copied or developed. The others are there.
struct IncompleteDelivery: LocalizedError {
    let files: [String]
    let reason: String
    /// Not a single file has arrived.
    var isEmpty = false

    var errorDescription: String? {
        if isEmpty { return "None of the photos could be delivered. \(reason)" }
        let names = files.prefix(5).joined(separator: ", ") + (files.count > 5 ? " and \(files.count - 5) more" : "")
        return "Not everything could be delivered. Missing: \(names). All other photos are in the folder. \(reason)"
    }
}

extension AppModel {
    /// Photos to deliver: the marked ones, or else those with stars, or else everything on the screen that was not rejected.
    var deliverable: Set<UUID> {
        let marked = chosen.count > 1 ? chosen : []
        // Asked once and not for every photo, or thousands of photos would take a second.
        let least = deliversStars ? 1 : 0
        return Set((marked.isEmpty ? session.groups.flatMap(\.shots).filter { $0.rating >= least } : session.shots(marked)).filter { shot in shot.lead.kind != .movie && shot.items.contains { $0.url != nil } }.map(\.id))
    }

    /// Whether there is anything to deliver. For buttons and menus, which ask often: it ends at the first photo found.
    var hasDeliverable: Bool { session.groups.contains { $0.shots.contains { $0.rating >= 0 && $0.lead.kind != .movie && $0.items.contains { $0.url != nil } } } }

    /// Whoever gives stars has chosen already.
    var deliversStars: Bool { session.filter == .all && session.groups.contains { $0.shots.contains { $0.rating > 0 } } }

    /// A camera with two cards can deliver a photo twice. One of them is enough: the larger one, because the cards can be set to different sizes. Its XMP file comes along.
    static func once(_ files: [URL]) -> [URL] {
        let types = Dictionary(grouping: files) { $0.pathExtension.lowercased() }
        guard types.values.contains(where: { $0.count > 1 }) else { return files }
        func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        let best = types.filter { $0.key != "xmp" }.mapValues { group in group.max { (size($0), -$0.lastPathComponent.count) < (size($1), -$1.lastPathComponent.count) }! }
        let stems = Set(best.values.map { $0.deletingPathExtension().lastPathComponent })
        let notes = types["xmp"].flatMap { group in group.first { stems.contains($0.deletingPathExtension().lastPathComponent) } ?? group.first }
        return files.filter { best.values.contains($0) || $0 == notes }
    }

    /// The name from the camera, and not the one with a number that the second card got.
    private static func shortest(_ urls: [URL], _ lead: URL) -> String { urls.map(\.lastPathComponent).min { ($0 as NSString).deletingPathExtension.count < ($1 as NSString).deletingPathExtension.count } ?? lead.lastPathComponent }

    func askForExport() {
        let shots = deliverable
        guard !shots.isEmpty else { return report(CameraError.deviceFailure("There are no photos on this Mac to deliver. Mark some, or change the filter.")) }
        exportRequest = ExportRequest(shots: shots)
    }

    func chooseExportFolder(for request: ExportRequest, _ settings: ExportSettings) {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.prompt = "Copy Here"
        panel.message = "Nothing in this folder is overwritten."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        export(request.shots, settings, to: folder)
    }

    /// Copies in the background, one photo after another. Existing files are never overwritten, and a file only gets its name once it is complete.
    func export(_ ids: Set<UUID>, _ settings: ExportSettings, to folder: URL) {
        exportRequest = nil
        store(settings, "export")
        struct Part: Sendable { let files: [URL], turns: Int, film: FilmRecipe?, name: String }
        let shots = session.shots(ids)
        let parts = shots.compactMap { shot -> Part? in
            let urls = shot.items.compactMap(\.url)
            guard let lead = shot.lead.url ?? urls.first else { return nil }
            if settings.kind == .originals {
                return Part(files: Self.once(session.files(of: shot)), turns: 0, film: nil, name: Self.shortest(urls, lead))
            }
            let source = filmSource(of: shot)
            return Part(files: [source?.url ?? lead], turns: shot.lead.turns, film: source?.recipe, name: Self.shortest(urls, lead))
        }
        guard !parts.isEmpty else { return }
        guard !PhotoLibrary.isCard(folder, own: session.folder) else { return report(CameraError.deviceFailure("This folder is on a camera's card, and the app never writes there. Choose another one.")) }
        guard FileManager.default.isWritableFile(atPath: folder.filePath) else { return report(CameraError.deviceFailure("Nothing can be saved in this folder, because it is protected. Choose another one.")) }
        if let free = freeSpace(folder) {
            let needed = settings.kind == .originals ? parts.flatMap(\.files).reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                : Int64(parts.count) * Int64(settings.pixels == 0 ? 30_000_000 : settings.pixels * settings.pixels)
            guard free > needed + Self.reservedBytes / 4 else {
                return report(CameraError.deviceFailure("There is not enough space in this folder: the photos need about \(needed.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US")))). Choose another disk."))
            }
        }
        let developer = developer, count = parts.count, title = "Delivering \(count) photo\(count == 1 ? "" : "s")"
        merges.add(.init(title: title, photos: parts.flatMap(\.files)) { progress in
            let exporter = PhotoExporter(), manager = FileManager.default
            var failed: [String] = [], reason = "", delivered = 0
            for (index, part) in parts.enumerated() {
                try Task.checkCancellation()
                let base = (part.name as NSString).deletingPathExtension, types = (settings.kind == .jpeg ? ["jpg"] : part.files.map(\.pathExtension)) + SessionStore.pairedTypes
                var stem = base, number = 2
                // RAW, JPEG and XMP of one photo keep a common name. For the same reason, a copy never gets the name of another photo that is there.
                while types.contains(where: { type in [type, type.uppercased()].contains { manager.fileExists(atPath: folder.appending(path: "\(stem).\($0)").filePath) } }) { (stem, number) = ("\(base)-\(number)", number + 1) }
                for file in part.files {
                    let target = folder.appending(path: "\(stem).\(settings.kind == .jpeg ? "jpg" : file.pathExtension)"), partial = folder.appending(path: ".\(UUID().uuidString).part")
                    do {
                        if settings.kind == .originals { try manager.copyItem(at: file, to: partial) } else if let film = part.film {
                            var recipe = film
                            if recipe.base == nil || recipe.analysis == nil || recipe.findsFrame { recipe = FilmAnalyzer.prepare(recipe, try developer.load(file, turns: part.turns, maxPixelSize: 2400)) }
                            // Without losses in between. Quality, size and what is left out are decided when the JPEG is written.
                            let full = folder.appending(path: ".\(UUID().uuidString).tif")
                            defer { try? manager.removeItem(at: full) }
                            try developer.develop(file, turns: part.turns, recipe, to: full, FilmExport(format: .tiff))
                            try exporter.write(full, to: partial, .init(maxPixelSize: settings.pixels == 0 ? nil : settings.pixels, quality: settings.quality / 100, isPrivate: settings.isPrivate))
                        } else {
                            try exporter.write(file, turns: part.turns, to: partial, .init(maxPixelSize: settings.pixels == 0 ? nil : settings.pixels, quality: settings.quality / 100, isPrivate: settings.isPrivate))
                        }
                        try manager.moveItem(at: partial, to: target)
                        delivered += 1
                    } catch {
                        try? manager.removeItem(at: partial)
                        // Without room or without the folder, all the others would fail too. One damaged photo is no reason to leave the rest out.
                        let ends: [CocoaError.Code] = [.fileWriteOutOfSpace, .fileWriteNoPermission, .fileWriteVolumeReadOnly]
                        if error is CancellationError || (error as? CocoaError).map({ ends.contains($0.code) }) == true || !manager.isWritableFile(atPath: folder.filePath) { throw error }
                        failed.append(file.lastPathComponent)
                        reason = error.localizedDescription
                    }
                }
                progress(Double(index + 1) / Double(count))
            }
            if !failed.isEmpty { throw IncompleteDelivery(files: failed, reason: reason, isEmpty: delivered == 0) }
        } finish: { [weak self] result in
            guard let self else { return }
            defer { updateActivity() }
            switch result {
            case .success: status = "Copied \(count) photo\(count == 1 ? "" : "s") to “\(folder.lastPathComponent)”"
            case .failure(let error as IncompleteDelivery):
                status = error.isEmpty ? "Nothing was copied to “\(folder.lastPathComponent)”" : "Copied the photos to “\(folder.lastPathComponent)”, except for \(error.files.count) file\(error.files.count == 1 ? "" : "s")"
                report(error)
            case .failure(is CancellationError): status = "Stopped. The photos copied so far are in “\(folder.lastPathComponent)”."
            case .failure(let error):
                status = "The photos could not all be copied to “\(folder.lastPathComponent)”"
                report(error)
            }
        })
        status = title
        updateActivity()
    }
}

/// What is delivered, and how.
struct ExportSheet: View {
    let model: AppModel
    let request: ExportRequest
    @State var settings: ExportSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Deliver \(request.shots.count) Photo\(request.shots.count == 1 ? "" : "s")").font(.system(size: 15, weight: .semibold))
            Text("Copies for a client, an editor or a print shop. Your own photos stay where they are.").font(Theme.label).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Picker("Kind", selection: $settings.kind) { ForEach(ExportSettings.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            if settings.kind == .originals {
                Note("RAW and JPEG files as they are, with the XMP files that hold stars and turns for Lightroom and Capture One.")
            } else {
                VStack(spacing: 8) {
                    Row(label: "Longest side", info: "The longer side of the picture in pixels. Smaller photos are not enlarged. 2048 is enough for screens, print needs the full size.") {
                        Picker("Longest side", selection: $settings.pixels) { ForEach(ExportSettings.sizes, id: \.self) { Text($0 == 0 ? "Full size" : "\($0) px").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
                    }
                    SliderRow(label: "Quality", value: $settings.quality, range: 50...100, standard: 90, info: "JPEG quality from 50 to 100. Above 90, files grow quickly and nobody sees a difference.") { "\(Int($0.rounded()))" }
                    SwitchRow("Leave out place and serial numbers", info: "Removes GPS data, the serial numbers of camera and lens and the name of the owner. Exposure and copyright stay.", isOn: $settings.isPrivate)
                }
                Note("In sRGB, turned upright. Film is developed with its recipe, and RAW files with the standard look of macOS, which can differ from the look of the camera.")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Choose Folder…") {
                    dismiss()
                    model.chooseExportFolder(for: request, settings)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 400).preferredColorScheme(.dark)
    }
}
