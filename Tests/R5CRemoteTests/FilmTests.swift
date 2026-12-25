import CameraCore
import FilmScan
import Foundation
import Merging
import Testing
@testable import Monitoring
@testable import R5CRemote

/// Film on the light table, from the live view to the saved picture. The simulator puts its set on the film that was chosen.
@MainActor
@Suite(.serialized)
struct FilmTests {
    private let defaults: UserDefaults
    private let root: URL

    init() throws {
        defaults = try temporaryDefaults()
        root = URL(filePath: try #require(defaults.string(forKey: "folder")), directoryHint: .isDirectory)
    }

    private func scanning(_ stock: String = "Kodak Portra 400", kind: FilmKind = .colorNegative) async throws -> AppModel {
        let model = try AppModel(defaults: defaults)
        model.film.settings.roll = FilmRecipe(kind: kind, stock: stock)
        model.film.settings.isOn = true
        model.select(connection: .simulatedPhoto)
        try await eventually("live") { model.isLive && model.hasPicture }
        try await eventually("film measured") { model.film.liveBase != nil && model.film.liveAnalysis != nil }
        return model
    }

    private func still(_ model: AppModel) async throws -> PixelFrame {
        let before = model.session.items.count
        model.grabStill()
        try await eventually("still") { model.session.items.count == before + 1 && model.session.items[0].url != nil }
        let url = try #require(model.session.items[0].url)
        return try #require(PixelFrame.load(url, maxPixelSize: 960, turns: 0))
    }

    private func photo(_ model: AppModel) async throws -> SessionItem {
        let known = Set(model.session.items.map(\.id))
        model.capture()
        try await eventually("photo") { model.session.items.contains { !known.contains($0.id) && $0.kind == .photo && $0.url != nil } && model.isIdle }
        return try #require(model.session.items.first { !known.contains($0.id) && $0.kind == .photo })
    }

    /// Brightness on a coarse grid, without the edge of the film.
    private func grid(_ frame: PixelFrame) -> [Double] {
        (0..<12).flatMap { row in (0..<18).map { column in
            let x = Int(Double(frame.width) * (0.12 + 0.76 * Double(column) / 17)), y = Int(Double(frame.height) * (0.14 + 0.72 * Double(row) / 11))
            var sum = 0.0
            for dy in -2...2 { for dx in -2...2 { let i = ((y + dy) * frame.width + x + dx) * 4; sum += Double(frame.bgra[i]) * 0.1 + Double(frame.bgra[i + 1]) * 0.6 + Double(frame.bgra[i + 2]) * 0.3 } }
            return sum / 25
        } }
    }

    private func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
        let top = zip(a, b).reduce(0) { $0 + ($1.0 - ma) * ($1.1 - mb) }
        return top / (a.reduce(0) { $0 + ($1 - ma) * ($1 - ma) } * b.reduce(0) { $0 + ($1 - mb) * ($1 - mb) }).squareRoot()
    }

    @Test(arguments: [("Kodak Portra 400", FilmKind.colorNegative), ("Kodak Tri-X 400", .blackAndWhite)])
    func liveViewOfANegativeIsPositive(stock: String, kind: FilmKind) async throws {
        let plain = try AppModel(defaults: try temporaryDefaults())
        plain.select(connection: .simulatedPhoto)
        try await eventually("live") { plain.isLive && plain.hasPicture }
        let scene = grid(try await still(plain))

        let model = try await scanning(stock, kind: kind)
        #expect(model.showsPositive)
        try await Task.sleep(for: .seconds(1.5))
        let positive = try await still(model)
        #expect(correlation(scene, grid(positive)) > 0.85)
        model.film.showsOriginal = true
        #expect(!model.showsPositive)
        try await Task.sleep(for: .milliseconds(300))
        #expect(correlation(scene, grid(try await still(model))) < -0.5)
        model.film.showsOriginal = false
        // Without film, the picture is an ordinary one again.
        model.film.settings.isOn = false
        #expect(model.film.liveBase == nil)
        try await eventually("scene is back") { !model.showsPositive }
    }

    @Test func newPhotosAreDevelopedAndRemembered() async throws {
        let model = try await scanning()
        let taken = try await photo(model), url = try #require(taken.url), original = try Data(contentsOf: url)
        #expect(taken.film?.stock == "Kodak Portra 400")
        model.show(taken)
        try await eventually("developed") { model.filmShot == taken.shot && model.filmRecipe.base != nil && model.filmRecipe.analysis != nil }
        let recipe = model.filmRecipe
        #expect(!recipe.findsFrame && recipe.frame != .full && recipe.frame.width > 0.7)
        let normal = grid(try await still(model))
        model.show(try #require(model.session.items.first { $0.id == taken.id }))
        try await eventually("shown") { model.filmShot == taken.shot }
        model.changeFilm { $0.exposure = 1.5 }
        try await Task.sleep(for: .milliseconds(700))
        let bright = grid(try await still(model))
        #expect(bright.reduce(0, +) > normal.reduce(0, +) * 1.15)
        // Only the record of the folder changed.
        #expect(try Data(contentsOf: url) == original)

        await model.shutdown()
        let next = try AppModel(defaults: defaults)
        next.session.refresh()
        await next.session.opened()
        let again = try #require(next.session.items.first { $0.name == taken.name })
        #expect(again.film?.exposure == 1.5 && again.film?.base == recipe.base && again.film?.frame == recipe.frame)
    }

    /// The live view once was developed in another color space, so the same recipe had stronger colors there.
    @Test func liveViewAndPhotoLookTheSame() async throws {
        func colors(_ frame: PixelFrame) -> [Double] {
            (0..<8).flatMap { row in (0..<12).flatMap { column -> [Double] in
                let x = Int(Double(frame.width) * (0.14 + 0.72 * Double(column) / 11)), y = Int(Double(frame.height) * (0.2 + 0.6 * Double(row) / 7))
                return (0..<3).map { c in
                    var sum = 0.0
                    for dy in -3...3 { for dx in -3...3 { sum += Double(frame.bgra[((y + dy) * frame.width + x + dx) * 4 + c]) } }
                    return sum / 49
                }
            } }
        }
        let model = try await scanning()
        // The table for the live view is made right after the first measurement.
        try await Task.sleep(for: .milliseconds(500))
        let live = colors(try await still(model)), taken = try await photo(model)
        model.film.settings.cropsNewPhotos = false
        model.show(taken)
        try await eventually("developed") { model.filmShot == taken.shot && model.filmRecipe.analysis != nil }
        // The live view is 16:9 and the photo 3:2, both from the same place, so only the overall color is compared.
        model.changeFilm { ($0.frame, $0.analysis) = (.full, nil) }
        try await eventually("measured again") { model.filmRecipe.analysis != nil }
        try await Task.sleep(for: .milliseconds(500))
        let still = colors(try await still(model))
        for c in 0..<3 {
            let a = stride(from: c, to: live.count, by: 3).map { live[$0] }.reduce(0, +) / 96, b = stride(from: c, to: still.count, by: 3).map { still[$0] }.reduce(0, +) / 96
            #expect(abs(a - b) < 12, "channel \(c): \(a) and \(b)")
        }
        // Strength of the colors: the mean distance between the strongest and the weakest channel.
        func strength(_ values: [Double]) -> Double { stride(from: 0, to: values.count, by: 3).reduce(0) { let part = values[$1..<$1 + 3]; return $0 + part.max()! - part.min()! } / 96 }
        #expect(abs(strength(live) / strength(still) - 1) < 0.15, "\(strength(live)) and \(strength(still))")
    }

    /// The whole photo used to be cropped again right away.
    @Test func wholePhotoStaysWhole() async throws {
        let model = try await scanning(), taken = try await photo(model)
        model.show(taken)
        try await eventually("developed") { model.filmShot == taken.shot && model.filmRecipe.analysis != nil }
        let small = try #require(model.imageSize)
        model.changeFilm { $0.frame = .full; $0.analysis = nil }
        try await eventually("measured again") { model.filmRecipe.analysis != nil && model.imageSize != small }
        #expect(model.filmRecipe.frame == .full)
    }

    @Test func markedPhotosAndRollsWorkTogether() async throws {
        let model = try await scanning()
        var taken: [SessionItem] = []
        for _ in 0..<3 {
            taken.append(try await photo(model))
            model.show(try #require(taken.last))
            try await eventually("developed") { model.filmShot == taken.last?.shot && model.filmRecipe.analysis != nil }
        }
        func film(_ index: Int) -> FilmRecipe? { model.session.items.first { $0.id == taken[index].id }?.film }
        model.markAll()
        #expect(model.chosen.count == 3)
        let frame = film(0)?.frame, base = film(0)?.base
        model.changeFilm { $0.contrast = 30; $0.frame = FilmFrame(x: 0.3, y: 0.3, width: 0.4, height: 0.4) }
        model.applyFilmToMarked()
        #expect(film(0)?.contrast == 30 && film(1)?.contrast == 30)
        #expect(film(0)?.frame == frame && film(0)?.base == base)
        model.markAll()
        model.analyzeRoll()
        try await eventually("roll") { film(0)?.analysis != nil && film(0)?.analysis == film(1)?.analysis && film(1)?.analysis == film(2)?.analysis }
        #expect(model.film.settings.roll.analysis == film(0)?.analysis)
        // Ordinary again.
        model.setFilm([taken[0].shot], isFilm: false)
        #expect(film(0) == nil && film(1) != nil)
    }

    @Test func positivesAreSavedNextToThePhoto() async throws {
        let model = try await scanning(), taken = try await photo(model), url = try #require(taken.url), original = try Data(contentsOf: url)
        model.film.settings.export = FilmExport(format: .tiff, space: .displayP3)
        model.film.settings.writesLUT = true
        model.film.settings.writesCameraRaw = true
        for round in 0..<2 {
            model.saveFilm([taken.shot])
            try await eventually("saved", within: .seconds(30)) { model.session.items.count { $0.kind == .merged } == round + 1 }
        }
        let results = model.session.items.filter { $0.kind == .merged }.compactMap(\.url), folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        #expect(Set(results.map(\.lastPathComponent)).count == 2 && results.allSatisfy { $0.lastPathComponent.hasPrefix(stem + "-Positive") && $0.pathExtension == "tif" })
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains { $0.hasSuffix(".cube") } && !names.contains { $0.contains(".part") })
        // The camera wrote a JPEG, and Camera Raw settings are for RAW files.
        #expect(!names.contains { $0.hasSuffix(".xmp") })
        #expect(try Data(contentsOf: url) == original)
        let file = try #require(names.first { $0.hasSuffix(".cube") })
        let lut = try CubeLUT(parsing: Data(contentsOf: folder.appending(path: file)))
        #expect(lut.size == 65)
        // Results are pictures, not film.
        #expect(model.session.items.filter { $0.kind == .merged }.allSatisfy { $0.film == nil })
    }

    @Test func placesCanBeMeasured() async throws {
        let model = try await scanning()
        model.film.pick = .base
        // The clear edge of the simulated film.
        model.pickFilm(x: 0.5, y: 0.04)
        #expect(model.film.pick == nil && model.film.isLiveBasePicked)
        let picked = try #require(model.film.liveBase)
        #expect(picked[0] > picked[1] && picked[1] > picked[2])
        try await eventually("measured with it") { model.film.liveAnalysis != nil }
        #expect(model.film.liveBase == picked)

        let taken = try await photo(model)
        model.show(taken)
        try await eventually("developed") { model.filmShot == taken.shot && model.filmRecipe.analysis != nil }
        model.film.pick = .neutral
        model.pickFilm(x: 0.4, y: 0.5)
        #expect(model.filmRecipe.temperature != 0 || model.filmRecipe.tint != 0)
        model.film.pick = .base
        model.pickFilm(x: 0.5, y: 0.04)
        #expect(model.film.settings.roll.base == model.filmRecipe.base)
        // Photos have a wider color space than the live view, so the numbers differ, but the mask is orange in both.
        let base = try #require(model.filmRecipe.base)
        #expect(base[0] > base[1] * 1.3 && base[1] > base[2] * 1.2)
    }

    @Test func otherXMPFilesAreNotReplaced() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: "IMG_0001.xmp")
        #expect(Sidecar.isFree(url))
        try Data(CameraRaw.sidecar(FilmRecipe(), rating: 3, orientation: 6).utf8).write(to: url)
        #expect(Sidecar.isFree(url) && Sidecar.read(url)?.rating == 3)
        try Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+0.50"/></rdf:RDF></x:xmpmeta>"#.utf8).write(to: url)
        #expect(!Sidecar.isFree(url))
    }

    /// A recipe of a later version must not cost the stars and series of the folder.
    @Test func unknownRecipesDoNoHarm() throws {
        var record = FolderRecord()
        record.files["A.JPG"] = FolderRecord.File(kind: .photo, date: Date(), detail: "", shot: UUID(), rating: 4, film: FilmRecipe())
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        var files = try #require(json["files"] as? [String: Any]), file = try #require(files["A.JPG"] as? [String: Any])
        file["film"] = ["kind": "Cyanotype", "stock": 7, "exposure": "much", "frame": ["x": 9]] as [String: Any]
        files["A.JPG"] = file
        json["files"] = files
        let read = try JSONDecoder().decode(FolderRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(read.files["A.JPG"]?.rating == 4)
        #expect(read.files["A.JPG"]?.film == FilmRecipe())
    }

    /// The crop belongs to a place on the film, whichever way the photo is turned.
    @Test func turnedPhotosKeepTheirCrop() async throws {
        let model = try await scanning(), taken = try await photo(model)
        func film() -> FilmRecipe? { model.session.items.first { $0.id == taken.id }?.film }
        model.show(taken)
        try await eventually("developed") { model.filmShot == taken.shot && model.filmRecipe.analysis != nil }
        model.changeFilm { $0.frame = FilmFrame(x: 0.1, y: 0.2, width: 0.5, height: 0.3) }
        model.rotate([taken.shot], by: 1)
        let turned = try #require(film()?.frame)
        #expect(abs(turned.x - 0.5) < 1e-9 && abs(turned.y - 0.1) < 1e-9 && abs(turned.width - 0.3) < 1e-9 && abs(turned.height - 0.5) < 1e-9)
        model.rotate([taken.shot], by: -1)
        #expect(abs((film()?.frame.x ?? 0) - 0.1) < 1e-9 && abs((film()?.frame.y ?? 0) - 0.2) < 1e-9)
        model.changeFilm { $0.isMirrored = true }
        model.rotate([taken.shot], by: 1)
        #expect(model.session.items.first { $0.id == taken.id }?.turns == 3)
    }

    /// Ordinary photos after a new start would otherwise be shown inverted.
    @Test func scanningEndsWithTheApp() throws {
        let model = try AppModel(defaults: defaults)
        model.film.settings.roll = FilmRecipe(kind: .blackAndWhite)
        model.film.settings.isOn = true
        let next = try AppModel(defaults: defaults)
        #expect(!next.film.settings.isOn && next.film.settings.roll.kind == .blackAndWhite)
    }

    @Test func cornersOfTheCropMoveAlone() {
        let frame = FilmFrame(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let larger = FilmOverlay.resized(frame, dx: 0.1, dy: 0.2, movesRight: true, movesBottom: true)
        #expect(abs(larger.x - 0.2) < 1e-9 && abs(larger.width - 0.6) < 1e-9 && abs(larger.height - 0.7) < 1e-9)
        let smallest = FilmOverlay.resized(frame, dx: 2, dy: -2, movesRight: false, movesBottom: false)
        #expect(abs(smallest.x - 0.65) < 1e-9 && abs(smallest.width - 0.05) < 1e-9 && smallest.y == 0 && abs(smallest.height - 0.7) < 1e-9)
    }
}
