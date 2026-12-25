import CameraCore
import Foundation
import Testing
@testable import FilmScan

/// Photographs a scene on film and puts it on a light table: linear light through the negative.
private func negative(_ scene: [SIMD3<Double>], width: Int, film: FilmStock, table: SIMD3<Double> = SIMD3(0.8, 0.9, 0.85), speed: Double = -1.2) -> FilmImage {
    FilmImage(width: width, height: scene.count / width, pixels: scene.map { light in
        SIMD3((0..<3).map { c in Float(table[c] * pow(10, -film.layers[c].density(log10(max(1e-4, light[c])) + speed))) })
    })
}

private func base(_ film: FilmStock, table: SIMD3<Double> = SIMD3(0.8, 0.9, 0.85)) -> [Double] { (0..<3).map { table[$0] * pow(10, -film.layers[$0].base) } }

/// Greys from four stops below to two and a half above middle grey.
private let greys = (0..<14).map { 0.18 * exp2(-4 + Double($0) / 2) }

@Test(arguments: FilmStock.all.filter { $0.kind.isNegative })
func layersCanBeUndone(film: FilmStock) {
    for layer in film.layers { for x in stride(from: layer.start - layer.toe, through: 0.5, by: 0.1) {
        #expect(abs(layer.exposure(above: layer.density(x) - layer.base) - x) < 1e-6)
    } }
}

@Test func theToeNeverJumps() {
    for film in FilmStock.all where film.kind.isNegative { for layer in film.layers {
        let values = stride(from: -0.3, through: 2.5, by: 0.002).map { layer.exposure(above: $0) }
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 && $1 - $0 < 0.08 && $0.isFinite }, "\(film.title)")
    } }
}

@Test(arguments: FilmStock.all.filter { $0.kind == .colorNegative })
func greyIsGreyFromShadowsToHighlights(film: FilmStock) {
    // The darkest grey is just dense enough, as in a normally exposed picture. The two before it are not.
    let speed = film.layers.map { $0.start + $0.toe * log(2) }.max()! - log10(greys[2])
    let image = negative(greys.map { SIMD3(repeating: $0) }, width: greys.count, film: film, speed: speed)
    var recipe = FilmRecipe(kind: .colorNegative, stock: film.id)
    recipe.base = base(film)
    recipe.analysis = FilmAnalysis(black: log10(greys[0]) + speed - 0.1, white: log10(greys.last!) + speed + 0.1)
    let model = FilmModel(recipe), shown = image.pixels.map(model.display)
    for (index, color) in shown.enumerated() { #expect(color.max() - color.min() < (index < 2 ? 0.04 : 0.012), "\(film.title) \(index) \(color)") }
    #expect(zip(shown, shown.dropFirst()).allSatisfy { $0.y < $1.y })
}

/// The reason for all the data sheets: without them, a cast tips over between shadows and highlights.
@Test func oneCurveForAllLayersGivesACast() {
    let film = FilmStock.find("Kodak Portra 400", kind: .colorNegative), image = negative(greys.map { SIMD3(repeating: $0) }, width: greys.count, film: film)
    let base = base(film), densities = image.pixels.map { p in (0..<3).map { -log10(Double(p[$0]) / base[$0]) } }
    let casts = densities.map { $0[2] - $0[0] }
    #expect(casts.last! - casts.first! > 0.15)
}

@Test func colorsKeepTheirHue() {
    let film = FilmStock.genericColor
    let image = negative([SIMD3(0.5, 0.1, 0.1), SIMD3(0.1, 0.4, 0.1), SIMD3(0.1, 0.1, 0.5), SIMD3(repeating: 0.18)], width: 4, film: film)
    var recipe = FilmRecipe()
    recipe.base = base(film)
    recipe.analysis = FilmAnalysis(black: -2.8, white: -1.2)
    let shown = image.pixels.map(FilmModel(recipe).display)
    #expect(shown[0].x > shown[0].y + 0.2 && shown[0].x > shown[0].z + 0.2)
    #expect(shown[1].y > shown[1].x + 0.2 && shown[1].y > shown[1].z + 0.2)
    #expect(shown[2].z > shown[2].x + 0.2 && shown[2].z > shown[2].y + 0.2)
    recipe.separation = 50
    let stronger = FilmModel(recipe).display(image.pixels[0])
    #expect(stronger.x - stronger.y > shown[0].x - shown[0].y)
    recipe.saturation = -100
    let gray = FilmModel(recipe).display(image.pixels[0])
    #expect(gray.max() - gray.min() < 0.001)
}

/// A frame with a clear edge, a bare strip of light table and a scene of many greys and colors.
private func frame(_ film: FilmStock, tint: SIMD3<Double> = .one, speed: Double = -1.2) -> FilmImage {
    let width = 300, height = 200, table = SIMD3<Double>(0.8, 0.9, 0.85)
    var pixels: [SIMD3<Float>] = []
    for y in 0..<height { for x in 0..<width {
        if y < 6 { pixels.append(SIMD3<Float>(table)); continue }
        if y < 16 || y >= height - 10 || x < 10 || x >= width - 10 { pixels.append(SIMD3((0..<3).map { Float(table[$0] * pow(10, -film.layers[$0].base)) })); continue }
        let light = 0.18 * exp2(Double(x) / Double(width) * 7 - 4), hue = Double(y - 16) / 168 * 6 * .pi
        let color = SIMD3(1 + 0.3 * sin(hue), 1 + 0.3 * sin(hue + 2.1), 1 + 0.3 * sin(hue + 4.2)) * tint * light
        pixels.append(SIMD3((0..<3).map { Float(table[$0] * pow(10, -film.layers[$0].density(log10(color[$0]) + speed))) }))
    } }
    return FilmImage(width: width, height: height, pixels: pixels)
}

@Test(arguments: ["Kodak Portra 400", "Kodak Ektar 100", "Fujifilm C200", "Agfa Vista 200"])
func baseIsFoundNextToTheLightTable(id: String) throws {
    let film = FilmStock.find(id, kind: .colorNegative), found = try #require(FilmAnalyzer.base(of: frame(film), kind: .colorNegative)), truth = base(film)
    for c in 0..<3 { #expect(abs(log10(found[c] / truth[c])) < 0.02, "\(id): \(found) instead of \(truth)") }
}

@Test func analysisFindsRangeAndCast() throws {
    let film = FilmStock.genericColor
    var recipe = FilmRecipe()
    recipe.base = base(film)
    let plain = try #require(FilmAnalyzer.analyze(frame(film), recipe)), warm = try #require(FilmAnalyzer.analyze(frame(film, tint: SIMD3(1.4, 1, 0.6)), recipe))
    #expect(plain.neutral.allSatisfy { abs($0) < 0.03 }, "\(plain)")
    #expect(abs(warm.neutral[0] + log10(1.4)) < 0.05 && abs(warm.neutral[2] - log10(1 / 0.6)) < 0.05, "\(warm)")
    #expect(plain.white - plain.black > 1.2 && plain.white - plain.black < 2.4)
    // A grey wall is not stretched until its grain shows.
    let wall = negative([SIMD3<Double>](repeating: SIMD3(repeating: 0.18), count: 40_000), width: 200, film: film)
    let even = try #require(FilmAnalyzer.analyze(wall, recipe))
    #expect(even.white - even.black >= 0.499)
}

@Test func pickedPlaceBecomesNeutral() {
    let film = FilmStock.genericColor, image = negative([SIMD3(0.25, 0.18, 0.12)], width: 1, film: film)
    var recipe = FilmRecipe()
    recipe.base = base(film)
    recipe.analysis = FilmAnalysis(black: -2.8, white: -1.2)
    (recipe.temperature, recipe.tint) = FilmAnalyzer.neutral(image.pixels[0], recipe)
    let color = FilmModel(recipe).display(image.pixels[0])
    #expect(color.max() - color.min() < 0.01, "\(color)")
}

@Test func tonesAlwaysRise() {
    var generator = SystemRandomNumberGenerator()
    for kind in FilmKind.allCases { for profile in ToneProfile.allCases { for _ in 0..<40 {
        var recipe = FilmRecipe(kind: kind)
        recipe.profile = profile
        for key in [\FilmRecipe.brightness, \.contrast, \.lights, \.darks] { recipe[keyPath: key] = Double.random(in: -100...100, using: &generator) }
        (recipe.softHighlights, recipe.softShadows) = (Double.random(in: 0...100, using: &generator), Double.random(in: 0...100, using: &generator))
        let curve = (0...300).map { FilmModel.tone(-0.5 + Double($0) / 150, recipe, channel: 1) }
        #expect(zip(curve, curve.dropFirst()).allSatisfy { $1 >= $0 - 1e-9 }, "\(recipe)")
        #expect(curve.allSatisfy { (0...1).contains($0) })
    } } }
}

@Test func kodachromeShadowsLoseTheirCast() {
    // A dark grey on the film, with the densities of the data sheet.
    let light = SIMD3<Float>(Float(pow(10, -2.67)), Float(pow(10, -2.36)), Float(pow(10, -2.20)))
    func cast(_ id: String) -> Float {
        var recipe = FilmRecipe(kind: .slide, stock: id)
        recipe.base = [pow(10, -0.18), pow(10, -0.16), pow(10, -0.16)]
        let color = FilmModel(recipe).display(light)
        return color.z - color.x
    }
    #expect(cast(FilmStock.genericSlide.id) > 0.02)
    #expect(abs(cast("Kodak Kodachrome")) < cast(FilmStock.genericSlide.id) / 3)
}

@Test func slidesStayPositive() {
    var recipe = FilmRecipe(kind: .slide)
    recipe.base = [0.8, 0.8, 0.8]
    let model = FilmModel(recipe), levels = [0.001, 0.01, 0.1, 0.4, 0.8].map { model.display(SIMD3(repeating: Float($0))).y }
    #expect(zip(levels, levels.dropFirst()).allSatisfy { $0 < $1 } && levels[0] < 0.1 && levels[4] > 0.95, "\(levels)")
}

@Test func tableMatchesTheModel() {
    let film = FilmStock.genericColor
    var recipe = FilmRecipe()
    recipe.base = base(film)
    recipe.analysis = FilmAnalysis(black: -2.9, white: -1.0)
    let model = FilmModel(recipe), size = 65, table = model.table(size: size)
    #expect(table.count == size * size * size * 4)
    // Red varies fastest.
    let light = SIMD3<Float>(Float(FilmModel.decode(40.0 / 64)), Float(FilmModel.decode(25.0 / 64)), Float(FilmModel.decode(18.0 / 64))), color = model.display(FilmModel.wide(light)), i = ((18 * size + 25) * size + 40) * 4
    for c in 0..<3 { #expect(abs(table[i + c] - color[c]) < 1e-5) }
}

@Test func recipesSurviveOtherVersions() throws {
    var recipe = FilmRecipe(kind: .slide, stock: "Kodak Kodachrome")
    (recipe.exposure, recipe.base, recipe.shadowColor, recipe.isMirrored) = (0.7, [0.5, 0.6, 0.7], FilmRecipe.Tint(warmth: 12), true)
    #expect(try JSONDecoder().decode(FilmRecipe.self, from: JSONEncoder().encode(recipe)) == recipe)
    let odd = Data(#"{"kind":"Color Negative","stock":"Maker Unknown 50","contrast":9000,"profile":"Dreamy","base":[0,1,2],"border":3,"later":true}"#.utf8)
    let read = try JSONDecoder().decode(FilmRecipe.self, from: odd)
    #expect(read.contrast == 100 && read.profile == .standard && read.base == nil && read.border == 0.4 && read.film == .genericColor)
}

@Test func adjustmentsAreCopiedWithoutMeasurements() {
    var mine = FilmRecipe(), other = FilmRecipe()
    (mine.base, mine.analysis, mine.frame) = ([0.5, 0.2, 0.1], FilmAnalysis(black: -2, white: -1), FilmFrame(x: 0.1, width: 0.5))
    (other.base, other.analysis, other.contrast) = ([0.4, 0.3, 0.2], FilmAnalysis(black: -3, white: 0), 30)
    let result = mine.adjusted(like: other)
    #expect(result.contrast == 30 && result.base == mine.base && result.analysis == mine.analysis && result.frame == mine.frame)
    other.stock = "Kodak Gold 200"
    #expect(mine.adjusted(like: other).analysis == nil)
}

@Test func largePreviewsAreFast() {
    let film = FilmStock.genericColor, image = frame(film)
    let large = FilmImage(width: 2100, height: 1400, pixels: (0..<2100 * 1400).map { image.pixels[$0 % image.pixels.count] })
    var recipe = FilmRecipe()
    recipe.base = base(film)
    let start = ContinuousClock.now, shown = large.developed(FilmModel(recipe)), time = ContinuousClock.now - start
    #expect(shown.width == 2100)
    // The thread sanitizer makes this about eighty times slower.
    let isChecked = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__tsan_init") != nil
    #expect(time < .seconds(isChecked ? 30 : 1), "\(time)")
    print("developing 2100 × 1400 took \(time)")
}

@Test func edgesOfTheFilmAreCroppedAway() throws {
    let film = FilmStock.genericColor, image = frame(film, speed: -0.7), found = try #require(FilmAnalyzer.frame(of: image, base: base(film), kind: .colorNegative))
    // The picture lies between 10 and 290, and between 16 and 190.
    #expect(abs(found.x - 10.0 / 300) < 0.02 && abs(found.y - 16.0 / 200) < 0.02 && abs(found.x + found.width - 290.0 / 300) < 0.02 && abs(found.y + found.height - 190.0 / 200) < 0.02, "\(found)")
    let part = image.framed(found)
    #expect(FilmAnalyzer.frame(of: part, base: base(film), kind: .colorNegative) == nil)
}

@Test func framesStayInsideThePhoto() {
    #expect(FilmFrame(x: 0.9, y: -1, width: 0.5, height: .infinity).valid == .full)
    #expect(FilmFrame(x: 0.9, y: -1, width: 0.5, height: 4).valid == FilmFrame(x: 0.5, y: 0, width: 0.5, height: 1))
    let image = FilmImage(width: 3, height: 1, pixels: [SIMD3(repeating: 1), SIMD3(repeating: 2), SIMD3(repeating: 3)])
    #expect(image.framed(.full, mirrored: true).pixels.map(\.x) == [3, 2, 1])
}

@Test func settingsForOtherProgramsAreValid() throws {
    let film = FilmStock.genericColor
    var recipe = FilmRecipe()
    (recipe.base, recipe.analysis) = (base(film), FilmAnalysis(black: -2.8, white: -1.0))
    let text = CameraRaw.sidecar(recipe, rating: 3, orientation: 6), document = try XMLDocument(xmlString: text)
    #expect(text.contains("xmp:Rating=\"3\"") && text.contains("tiff:Orientation=\"6\""))
    for name in ["Red", "Green", "Blue"] {
        let points = try document.nodes(forXPath: "//*[local-name()='ToneCurvePV2012\(name)']//*[local-name()='li']").compactMap(\.stringValue).map { $0.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
        #expect(points.count > 10 && points.allSatisfy { $0.count == 2 && (0...255).contains($0[1]) } && points.first?[0] == 0 && points.last?[0] == 255)
        // Turned around: dense places of the negative become bright.
        #expect(points.first![1] > 200 && points.last![1] < 30, "\(points)")
        #expect(zip(points, points.dropFirst()).allSatisfy { $0[0] < $1[0] && $0[1] >= $1[1] })
    }
}
