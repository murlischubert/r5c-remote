import CameraCore
import FilmScan
import Foundation
import Merging
import Monitoring
import Observation

struct SavedFilmRecipe: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var recipe: FilmRecipe
}

/// What is kept for the next start.
struct FilmSettings: Codable, Equatable {
    /// Film is on the light table: the live view is shown as a positive, and new photos get the recipe.
    var isOn = false
    /// For the live view and for new photos.
    var roll = FilmRecipe()
    /// Scopes and aids judge the positive of the live view. Otherwise they show the light that reaches the sensor, which counts for the exposure.
    var measuresPositive = false
    var cropsNewPhotos = true
    /// New photos get black, white and color of the roll instead of their own.
    var sharesAnalysis = false
    var export = FilmExport()
    var writesCameraRaw = false
    var writesLUT = false
    var saved: [SavedFilmRecipe] = []
}

/// State of photographing and developing film.
@MainActor
@Observable
final class FilmDesk {
    enum Pick: Equatable { case base, neutral }

    var settings: FilmSettings { didSet { if settings != oldValue { changed(oldValue) } } }
    /// Shows the photo or the live view as it is.
    var showsOriginal = false { didSet { if showsOriginal != oldValue { onView() } } }
    /// The next click in the viewer measures a place.
    var pick: Pick? { didSet { if pick != oldValue { onView() } } }
    /// The whole photo with a frame to move is in the viewer.
    var isFraming = false { didSet { if isFraming != oldValue { onView() } } }
    /// The live view keeps its brightness and color while the film is moved.
    var holdsLive = false
    /// Measured in the live view. The camera has already processed that picture, so its values are not those of the photos.
    var liveBase: [Double]?
    var liveAnalysis: FilmAnalysis?
    /// The base was picked by hand, so it is not measured again.
    var isLiveBasePicked = false

    @ObservationIgnored var onSettings: (_ old: FilmSettings) -> Void = { _ in }
    @ObservationIgnored var onView: () -> Void = {}

    init(_ settings: FilmSettings) {
        self.settings = settings
        // After a new start, ordinary photos must not be taken for film.
        self.settings.isOn = false
    }

    private func changed(_ old: FilmSettings) { onSettings(old) }

    var showsWholePhoto: Bool { isFraming || pick == .base }

    /// Recipe of a photo that has just been taken.
    var newPhoto: FilmRecipe {
        var recipe = settings.roll
        if !settings.sharesAnalysis { recipe.analysis = nil }
        recipe.findsFrame = settings.cropsNewPhotos
        return recipe
    }

    func forgetLive() { (liveBase, liveAnalysis, isLiveBasePicked) = (nil, nil, false) }
}

extension FilmStock {
    /// For the simulator, which only shows film with three layers of color or one of silver.
    var simulated: SimulatedFilm? {
        guard kind.isNegative else { return nil }
        let parts = layers.map { SimulatedFilm.Layer(base: $0.base, slope: $0.slope, toe: $0.toe, start: $0.start) }
        return SimulatedFilm(red: parts[0], green: parts[1], blue: parts[2])
    }
}

/// Measures the live view away from the main thread.
enum LiveFilm {
    /// Smooths small changes, so the picture does not flicker with the noise of the live view.
    static func measure(_ frame: VideoFrame, _ recipe: FilmRecipe, base: [Double]?, keepsBase: Bool, last: FilmAnalysis?, expandsRange: Bool) -> (base: [Double], analysis: FilmAnalysis)? {
        guard let sample = frame.sample(maxPixelSize: 480, expandsRange: expandsRange) else { return nil }
        let image = FilmImage(sample)
        var recipe = recipe
        // Values of the photos do not fit the live view.
        (recipe.base, recipe.analysis) = (keepsBase ? base : nil, nil)
        recipe = FilmAnalyzer.prepare(recipe, image)
        guard let newBase = recipe.base, var analysis = recipe.analysis else { return nil }
        if let last {
            func near(_ a: Double, _ b: Double) -> Double { abs(a - b) < 0.015 ? a : a + (b - a) * 0.6 }
            analysis = FilmAnalysis(black: near(last.black, analysis.black), white: near(last.white, analysis.white), neutral: zip(last.neutral, analysis.neutral).map(near))
        }
        if let base, !keepsBase, zip(base, newBase).allSatisfy({ abs(log10($0 / $1)) < 0.01 }) { return (base, analysis) }
        return (newBase, analysis)
    }

    static let size = 49

    static func look(_ recipe: FilmRecipe, base: [Double], analysis: FilmAnalysis, then lut: CubeLUT?, strength: Double) -> CubeLUT {
        let film = CubeLUT(size: size, rgba: FilmModel(recipe, base: base, analysis: analysis).table(size: size))
        return lut.map { film.followed(by: $0, strength: Float(min(1, max(0, strength)))) } ?? film
    }
}
