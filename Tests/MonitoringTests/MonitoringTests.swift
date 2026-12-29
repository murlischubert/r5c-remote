import CameraCore
import Foundation
import Testing
@testable import Monitoring

private func solid(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> PixelFrame {
    PixelFrame(width: 8, height: 8, bgra: (0..<64).flatMap { _ in [b, g, r, 255] })
}

@Test func whiteIsAtTheTopOfTheWaveform() {
    let scopes = ReferenceAnalyzer.analyze(solid(255, 255, 255), options: AnalysisOptions()).scopes
    #expect(scopes.waveform(.luma).prefix(8).allSatisfy { $0 == 8 })
    #expect(scopes.sampleCount == 64)
    #expect(scopes.clippedFraction == 1)
}

@Test func channelsAreSeparated() {
    let scopes = ReferenceAnalyzer.analyze(solid(200, 100, 50), options: AnalysisOptions()).scopes
    #expect(Array(scopes.histogram(.red))[200] == 64)
    #expect(Array(scopes.histogram(.green))[100] == 64)
    #expect(Array(scopes.histogram(.blue))[50] == 64)
}

@Test func vectorscopeShowsHueDirection() {
    func cell(_ frame: PixelFrame) -> (x: Int, y: Int) {
        let index = ReferenceAnalyzer.analyze(frame, options: AnalysisOptions()).scopes.vectorscope.firstIndex { $0 > 0 }!
        return (index % ScopeData.vectorscopeSize, index / ScopeData.vectorscopeSize)
    }
    #expect(cell(solid(120, 120, 120)) == (128, 127))
    #expect(cell(solid(200, 0, 0)).y < 60)
    #expect(cell(solid(0, 0, 200)).x > 196)
}

@Test func falseColorBandsDoNotOverlap() {
    #expect(ReferenceAnalyzer.falseColor(102) == (0, 180, 60))
    #expect(ReferenceAnalyzer.falseColor(255) == (230, 0, 0))
    for curve in SignalCurve.allCases {
        for bands in [FalseColorBand.bands(for: curve), FalseColorBand.stops(for: curve)] {
            for (a, b) in zip(bands, bands.dropFirst()) { #expect(a.range.upperBound <= b.range.lowerBound + 1e-9, "\(curve) \(a.label)") }
        }
        // Middle grey is where the curve puts 18% of the light, in both scales.
        let grey = curve.level(ofLight: 0.18) * 100
        #expect(FalseColorBand.stops(for: curve).first { $0.range.contains(grey) }?.label == "Middle grey" && FalseColorBand.bands(for: curve)[2].range.contains(grey))
    }
}

@Test func hdrCurvesMatchThePublishedValues() {
    // ITU-R BT.2100: 100 cd/m² are 50.8% in PQ, 1000 are 75.2%, 10,000 are 100%.
    for (nits, level) in [(0.0, 0.0), (100, 0.5081), (1000, 0.7518), (4000, 0.9026), (10000, 1)] {
        #expect(abs(PQ.encode(nits) - level) < 0.0002, "\(nits)")
        #expect(abs(PQ.decode(PQ.encode(nits)) - nits) < 0.001 * max(1, nits))
    }
    #expect(abs(HLG.encode(1.0 / 12) - 0.5) < 1e-9 && abs(HLG.encode(1) - 1) < 1e-6)
    // ITU-R BT.2408, table 1: middle grey at 38% and 26 cd/m², white paper at 58% (PQ) and 75% (HLG) and 203 cd/m², the 90% patch at 57%, 73% and 179 cd/m².
    for (curve, light, percent, nits) in [(SignalCurve.pq, 0.18, 38.0, 26.0), (.pq, 1, 58, 203), (.pq, 0.9, 57, 179), (.hlg, 0.18, 38, 26), (.hlg, 1, 75, 203), (.hlg, 0.9, 73, 179)] {
        let level = curve.level(ofLight: light)
        #expect(abs(level * 100 - percent) < 0.6, "\(curve) \(light): \(level)")
        #expect(abs(curve.nits(ofLevel: level)! - nits) < 1.5, "\(curve) \(light)")
    }
    for curve in SignalCurve.allCases {
        for light in [0.002, 0.018, 0.18, 0.36, 0.9] { #expect(abs(curve.light(ofLevel: curve.level(ofLight: light)) - light) < 0.002 * light + 1e-6, "\(curve) \(light)") }
        // Only where Canon has published the curve.
        #expect(curve.stops(ofLevel: curve.level(ofLight: 0.72)).map { abs($0 - 2) < 0.02 } == (curve.isKnown ? true : nil))
    }
}

@Test func canonLog3MatchesThePublishedValues() {
    // Reference values of the colour-science library, which follows Canon's document.
    #expect(abs(CanonLog3.encode(0) - 0.073059361) < 1e-6)
    #expect(abs(CanonLog3.encode(0.18) - 0.327953896) < 1e-6)
    // Canon's newer formula gives codes of 1023. Converted to the range from 64 to 940, both have to agree.
    for light in [0, 0.18, 0.36, 0.9, 4] {
        let x = light / 0.9, code = x <= 0.014 ? 1.9754798 * x + 0.12512219 : 0.36726845 * log10(x * 14.98325 + 1) + 0.12240537
        #expect(abs(CanonLog3.encode(light) - (code * 1023 - 64) / 876) < 2e-4, "\(light)")
    }
    for light in [-0.02, 0, 0.005, 0.02, 0.18, 0.9, 4, 14] { #expect(abs(CanonLog3.decode(CanonLog3.encode(light)) - light) < 1e-6 * max(1, light)) }
    let bands = FalseColorBand.bands(for: .canonLog3)
    #expect(bands[2].range.contains(32.8) && bands[3].range.contains(43.2))
}

@Test func builtInLUTKeepsGreyNeutralAndRollsOff() {
    let lut = CubeLUT.canonLog3ToRec709, n = lut.size
    func grey(_ i: Int) -> [Float] { Array(lut.rgba[(i * n * n + i * n + i) * 4..<(i * n * n + i * n + i) * 4 + 3]) }
    for i in 0..<n { #expect(grey(i).max()! - grey(i).min()! < 0.004, "\(i)") }
    for i in 1..<n { #expect(grey(i)[1] >= grey(i - 1)[1]) }
    // Close to middle grey, the LUT gives the level that Rec. 709 has for the same light.
    #expect(abs(grey(11)[1] - Float(SignalCurve.rec709.level(ofLight: CanonLog3.decode(11.0 / 32)))) < 0.01)
    #expect(grey(0)[1] == 0 && grey(n - 1)[1] > 0.99)
}

@Test func settingsOfEarlierVersionsAreKept() throws {
    let old = Data(#"{"zebra":true,"zebraThreshold":70,"peaking":false,"peakingThreshold":90,"falseColor":true,"lutStrength":0.5,"expandsRange":true}"#.utf8)
    #expect(try JSONDecoder().decode(AnalysisOptions.self, from: old)
        == AnalysisOptions(zebra: true, zebraThreshold: 70, peakingThreshold: 90, falseColor: true, lutStrength: 0.5, expandsRange: true))
}

@Test func parsesCubeFile() throws {
    var text = "TITLE \"Test\"\n# comment\nLUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 0.0 1.0\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n"
    for b in 0...1 { for g in 0...1 { for r in 0...1 { text += "\(r).0 \(g).0 \(b).0\r\n" } } }
    let lut = try CubeLUT(parsing: text)
    #expect(lut.size == 2)
    #expect(Array(lut.rgba[4..<8]) == [1, 0, 0, 1])
}

@Test func rejectsBrokenCubeFiles() {
    #expect(throws: CubeLUT.ParseError.missingSize) { try CubeLUT(parsing: "0 0 0\n") }
    #expect(throws: CubeLUT.ParseError.wrongEntryCount(expected: 8, found: 1)) { try CubeLUT(parsing: "LUT_3D_SIZE 2\n0 0 0\n") }
    #expect(throws: CubeLUT.ParseError.malformedLine(2)) { try CubeLUT(parsing: "LUT_3D_SIZE 2\n0 abc 0\n") }
    #expect(throws: CubeLUT.ParseError.malformedLine(2)) { try CubeLUT(parsing: "LUT_3D_SIZE 2\n0 0\n0 0 0 0\n") }
    #expect(throws: CubeLUT.ParseError.malformedLine(2)) { try CubeLUT(parsing: "LUT_3D_SIZE 2\n0 0 0 1\n") }
    #expect(throws: CubeLUT.ParseError.malformedLine(1)) { try CubeLUT(parsing: "nan 0 0\n") }
    #expect(throws: CubeLUT.ParseError.unsupported("domain other than 0 to 1")) { try CubeLUT(parsing: "LUT_3D_INPUT_RANGE -1 2\n") }
    #expect(throws: CubeLUT.ParseError.missingSize) { try CubeLUT(parsing: "") }
    #expect(throws: CubeLUT.ParseError.missingSize) { try CubeLUT(parsing: "\u{0C}\n\u{A0}\n") }
    #expect(throws: Never.self) { try CubeLUT(parsing: "\u{FEFF}LUT_3D_SIZE 2\n" + String(repeating: "0 0 0\n", count: 8)) }
}
