import Foundation
import Testing
@testable import Monitoring

@Test func writtenLUTsCanBeReadAgain() throws {
    let lut = CubeLUT.canonLog3ToRec709, text = lut.text(title: "A \"quoted\"\ntitle", comments: ["Two\nlines"]), read = try CubeLUT(parsing: text)
    #expect(read.size == lut.size && zip(read.rgba, lut.rgba).allSatisfy { abs($0 - $1) < 1e-6 })
    #expect(text.hasPrefix("# Two\n# lines\nTITLE \"A quotedtitle\"\nLUT_3D_SIZE 33\n") && !text.contains("e-"))
}

@Test func lutsCanBeCombined() {
    let steps = (0..<17).map { Float($0) / 16 }
    func cube(_ change: (SIMD3<Float>) -> SIMD3<Float>) -> CubeLUT {
        CubeLUT(size: 17, rgba: steps.flatMap { b in steps.flatMap { g in steps.flatMap { r in let c = change(SIMD3(r, g, b)); return [c.x, c.y, c.z, 1] } } })
    }
    let invert = cube { 1 - $0 }, swap = cube { SIMD3($0.z, $0.x, $0.y) }, both = invert.followed(by: swap)
    let color = both.color(0.2, 0.5, 0.9)
    #expect(abs(color.x - 0.1) < 1e-4 && abs(color.y - 0.8) < 1e-4 && abs(color.z - 0.5) < 1e-4)
    let half = invert.followed(by: swap, strength: 0).color(0.2, 0.5, 0.9)
    #expect(abs(half.x - 0.8) < 1e-4 && abs(half.y - 0.5) < 1e-4 && abs(half.z - 0.1) < 1e-4)
}
