import CameraCore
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
    #expect(cell(solid(120, 120, 120)) == (64, 63))
    #expect(cell(solid(200, 0, 0)).y < 30)
    #expect(cell(solid(0, 0, 200)).x > 98)
}

@Test func falseColorBandsDoNotOverlap() {
    #expect(ReferenceAnalyzer.falseColor(102) == (0, 180, 60))
    #expect(ReferenceAnalyzer.falseColor(255) == (230, 0, 0))
    for (a, b) in zip(FalseColorBand.all, FalseColorBand.all.dropFirst()) { #expect(a.range.upperBound <= b.range.lowerBound) }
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
