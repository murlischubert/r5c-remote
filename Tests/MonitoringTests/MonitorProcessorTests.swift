import CameraCore
import Foundation
import Metal
import Testing
@testable import Monitoring

/// Reproducible noise, so all levels and colours occur.
private func noise(_ width: Int, _ height: Int) -> PixelFrame {
    var state: UInt32 = 12345
    let bytes = [UInt8](unsafeUninitializedCapacity: width * height * 4) { out, count in
        for i in 0..<(width * height) {
            for c in 0..<3 {
                state = state &* 1_664_525 &+ 1_013_904_223
                out[i * 4 + c] = UInt8(state >> 24)
            }
            out[i * 4 + 3] = 255
        }
        count = width * height * 4
    }
    return PixelFrame(width: width, height: height, bgra: bytes)
}

private func pixels(_ texture: any MTLTexture) -> [UInt8] { PixelFrame(texture).bgra }

private func cube(size: Int, _ map: (Float, Float, Float) -> (Float, Float, Float)) throws -> CubeLUT {
    var text = "LUT_3D_SIZE \(size)\n"
    let n = Float(size - 1)
    for b in 0..<size { for g in 0..<size { for r in 0..<size {
        let c = map(Float(r) / n, Float(g) / n, Float(b) / n)
        text += "\(c.0) \(c.1) \(c.2)\n"
    } } }
    return try CubeLUT(parsing: text)
}

@Test(arguments: [
    AnalysisOptions(),
    AnalysisOptions(zebra: true, zebraThreshold: 70),
    AnalysisOptions(peaking: true),
    AnalysisOptions(falseColor: true),
    AnalysisOptions(falseColor: true, curve: .canonLog3),
    AnalysisOptions(falseColor: true, curve: .pq, space: .bt2020),
    AnalysisOptions(falseColor: true, falseColorInStops: true, curve: .canonLog3, space: .cinemaGamut),
    AnalysisOptions(falseColor: true, falseColorInStops: true, curve: .hlg, space: .bt2020, vectorZoom: 2, vectorRange: .middle),
    AnalysisOptions(zebraBand: true, zebraBandLevel: 40, vectorZoom: 4, vectorRange: .highlights),
    AnalysisOptions(zebra: true, zebraThreshold: 60, peaking: true, space: .bt2020, zebraBand: true, zebraBandLevel: 55, vectorRange: .shadows),
    AnalysisOptions(expandsRange: true),
    AnalysisOptions(zebra: true, zebraThreshold: 90, peaking: true, expandsRange: true),
    AnalysisOptions(zebra: true, zebraThreshold: 80, peaking: true, peakingThreshold: 200, falseColor: true),
])
func gpuMatchesReference(options: AnalysisOptions) throws {
    let frame = noise(320, 180)
    let gpu = try MonitorProcessor().process(VideoFrame(frame), options: options)
    let reference = ReferenceAnalyzer.analyze(frame, options: options)
    #expect(gpu.scopes == reference.scopes)
    #expect(pixels(gpu.texture) == reference.image)
}

@Test func largeFramesAreSampledOnAGrid() throws {
    let white = PixelFrame(width: 1920, height: 1080, bgra: [UInt8](repeating: 255, count: 1920 * 1080 * 4))
    let scopes = try MonitorProcessor().process(VideoFrame(white), options: AnalysisOptions()).scopes
    #expect(scopes.sampleCount == 960 * 540)
    #expect(scopes.clippedFraction == 1)
}

@Test func lutIsAppliedAndRemoved() throws {
    let frame = noise(64, 64), processor = try MonitorProcessor()
    try processor.setLUT(cube(size: 17) { r, g, b in (b, g, r) })
    let swapped = pixels(try processor.process(VideoFrame(frame), options: AnalysisOptions()).texture)
    var worst = 0
    for i in stride(from: 0, to: swapped.count, by: 4) {
        worst = max(worst, abs(Int(swapped[i]) - Int(frame.bgra[i + 2])), abs(Int(swapped[i + 2]) - Int(frame.bgra[i])))
    }
    #expect(worst <= 2)
    try processor.setLUT(nil)
    #expect(pixels(try processor.process(VideoFrame(frame), options: AnalysisOptions()).texture) == frame.bgra)
}

/// The vectorscope looks at colors with the LUT, the waveform at the signal, unless somebody wants it the other way.
@Test func scopesMeasureBeforeOrAfterTheLUT() throws {
    let frame = noise(64, 64), processor = try MonitorProcessor()
    let plain = ReferenceAnalyzer.analyze(frame, options: AnalysisOptions(space: .bt2020)).scopes
    // A LUT that only swaps red and blue, so that the result is exact.
    try processor.setLUT(cube(size: 2) { r, g, b in (b, g, r) })
    let texture = try processor.process(VideoFrame(frame), options: AnalysisOptions()).texture, swapped = ReferenceAnalyzer.analyze(PixelFrame(texture), options: AnalysisOptions()).scopes
    let usual = try processor.process(VideoFrame(frame), options: AnalysisOptions(space: .bt2020)).scopes
    #expect(usual.waveform == plain.waveform && usual.histogram == plain.histogram && usual.vectorscope == swapped.vectorscope)
    let other = try processor.process(VideoFrame(frame), options: AnalysisOptions(space: .bt2020, vectorAfterLUT: false, waveformAfterLUT: true)).scopes
    #expect(other.waveform == swapped.waveform && other.histogram == swapped.histogram && other.vectorscope == plain.vectorscope)
    // Without its LUT, for example for a finished still, everything measures the picture itself.
    #expect(try processor.process(VideoFrame(frame), options: AnalysisOptions(waveformAfterLUT: true), isStill: true, usesLUT: false).scopes == ReferenceAnalyzer.analyze(frame, options: AnalysisOptions()).scopes)
}

@Test func cleanOutputHasLUTButNoAids() throws {
    let frame = noise(64, 64), processor = try MonitorProcessor()
    let options = AnalysisOptions(zebra: true, zebraThreshold: 50, peaking: true, falseColor: true)
    #expect(try processor.process(VideoFrame(frame), options: options).clean == nil)
    let result = try processor.process(VideoFrame(frame), options: options, wantsClean: true)
    #expect(pixels(try #require(result.clean)) == frame.bgra)
    #expect(pixels(result.texture) != frame.bgra)
    try processor.setLUT(cube(size: 2) { _, _, _ in (0, 0, 0) })
    #expect(pixels(try #require(try processor.process(VideoFrame(frame), options: options, wantsClean: true).clean))[0] == 0)
}

@Test func lutStrengthMixesWithOriginal() throws {
    let white = PixelFrame(width: 8, height: 8, bgra: [UInt8](repeating: 255, count: 256)), processor = try MonitorProcessor()
    try processor.setLUT(cube(size: 2) { _, _, _ in (0, 0, 0) })
    for (strength, expected) in [(0.0, 255), (0.5, 128), (1.0, 0)] {
        let value = Int(pixels(try processor.process(VideoFrame(white), options: AnalysisOptions(lutStrength: strength)).texture)[0])
        #expect(abs(value - expected) <= 1)
    }
}

@Test func simulatorDeliversVideoFrames() async throws {
    let camera = SimulatedCamera(mode: .video)
    _ = try await camera.connect()
    let source = BackendLiveViewSource(camera: camera, framesPerSecond: 100)
    let (stream, continuation) = AsyncStream.makeStream(of: VideoFrame.self)
    try await source.start(onFrame: { continuation.yield($0) }, onAudio: { _ in }, onFailure: { _ in continuation.finish() })
    var received = 0
    for await _ in stream {
        received += 1
        if received == 3 { break }
    }
    await source.stop()
    #expect(received == 3)
}

@Test func liveViewFailureIsReported() async throws {
    let camera = SimulatedCamera(mode: .photo)
    _ = try await camera.connect()
    let source = BackendLiveViewSource(camera: camera, framesPerSecond: 100)
    let (stream, continuation) = AsyncStream.makeStream(of: String.self)
    try await source.start(onFrame: { _ in }, onAudio: { _ in }, onFailure: { continuation.yield($0.localizedDescription) })
    await camera.disconnect()
    var iterator = stream.makeAsyncIterator()
    #expect(await iterator.next() == CameraError.notConnected.localizedDescription)
    await source.stop()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_BENCH"] != nil))
func benchmark4K() throws {
    let processor = try MonitorProcessor()
    try processor.setLUT(cube(size: 33) { r, g, b in (r, g, b) })
    let options = AnalysisOptions(zebra: true, peaking: true, falseColor: true)
    let flat = PixelFrame(width: 3840, height: 2160, bgra: [UInt8](repeating: 128, count: 3840 * 2160 * 4))
    for (label, image) in [("noise", noise(3840, 2160)), ("flat", flat)] {
        let frame = try VideoFrame(image)
        for _ in 0..<20 { _ = try processor.process(frame, options: options) }
        let clock = ContinuousClock()
        let times = try (0..<200).map { _ in try clock.measure { _ = try processor.process(frame, options: options) } }.sorted()
        print("BENCH 4K \(label): Median \(times[100]), p95 \(times[190]), max \(times[199])")
    }
}

@Test func sourceEndsWithItsOwner() async throws {
    let camera = SimulatedCamera(mode: .video)
    _ = try await camera.connect()
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    var source: BackendLiveViewSource? = BackendLiveViewSource(camera: camera, framesPerSecond: 100)
    // The handlers are released with the source's task, which ends the stream.
    final class Ending: Sendable {
        let action: @Sendable () -> Void
        init(_ action: @escaping @Sendable () -> Void) { self.action = action }
        deinit { action() }
    }
    var ending: Ending? = Ending { continuation.finish() }
    try await source?.start(onFrame: { [ending] _ in _ = ending }, onAudio: { _ in }, onFailure: { _ in })
    ending = nil
    source = nil
    for await _ in stream {}
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_BENCH"] != nil))
func benchmarkScopeImages() throws {
    let scopes = try MonitorProcessor().process(VideoFrame(noise(3840, 2160)), options: AnalysisOptions()).scopes
    for mode in WaveformMode.allCases {
        let times = (0..<200).map { _ in ContinuousClock().measure { _ = ScopeImages(scopes, mode: mode) } }.sorted()
        print("BENCH scope images \(mode.rawValue): Median \(times[100]), p95 \(times[190])")
    }
}

@Test(arguments: [640, 1088, 1280, 1920, 2048, 3840, 4096])
func evenPicturesHaveAnEvenWaveform(width: Int) throws {
    let grey = PixelFrame(width: width, height: 64, bgra: [UInt8](repeating: 128, count: width * 64 * 4))
    let scopes = try MonitorProcessor().process(VideoFrame(grey), options: AnalysisOptions()).scopes
    let row = ScopeData.waveformRows - 1 - 128 * ScopeData.waveformRows / 256
    let line = Array(scopes.waveform(.luma))[row * scopes.waveformColumns ..< (row + 1) * scopes.waveformColumns]
    // Only the last column may cover less when the width does not divide evenly.
    #expect(Set(line.dropLast()).count == 1)
    #expect(line.reduce(0, +) == scopes.sampleCount)
    #expect(scopes.waveformColumns <= MonitorProcessor.maxWaveformColumns)
}

private actor MoodyCamera: CameraBackend {
    nonisolated let displayName = "Moody"
    private let onFrame: @Sendable (Int) async throws -> Void
    private var count = 0
    init(_ onFrame: @escaping @Sendable (Int) async throws -> Void) { self.onFrame = onFrame }
    func connect() async throws -> CameraInfo { CameraInfo(model: "", mode: .photo, capabilities: .liveView) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.notConnected }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { throw CameraError.notConnected }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
    func liveViewFrame() async throws -> PixelFrame {
        count += 1
        try await onFrame(count)
        return PixelFrame(width: 8, height: 8, bgra: [UInt8](repeating: 0, count: 256))
    }
}

@Test func liveViewSurvivesSingleFailures() async throws {
    let source = BackendLiveViewSource(camera: MoodyCamera { if $0 == 2 || $0 == 3 { throw CameraError.deviceFailure("focusing") } }, framesPerSecond: 200)
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    try await source.start(onFrame: { _ in continuation.yield(true) }, onAudio: { _ in }, onFailure: { _ in continuation.yield(false) })
    var results: [Bool] = []
    for await result in stream { results.append(result); if results.count == 4 { break } }
    await source.stop()
    #expect(results == [true, true, true, true])
}

@Test func stoppingDoesNotWaitForTheCamera() async throws {
    let source = BackendLiveViewSource(camera: MoodyCamera { if $0 > 1 { try? await Task.sleep(for: .seconds(30), tolerance: .zero); _ = $0 } }, framesPerSecond: 200)
    try await source.start(onFrame: { _ in }, onAudio: { _ in }, onFailure: { _ in })
    try await Task.sleep(for: .milliseconds(50))
    let clock = ContinuousClock(), start = clock.now
    await source.stop()
    #expect(clock.now - start < .seconds(1))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_BENCH"] != nil))
func benchmarkLUTImport() throws {
    for size in [33, 65, 128] {
        let data = Data(("LUT_3D_SIZE \(size)\n" + String(repeating: "0.123456 0.654321 1.000000\n", count: size * size * size)).utf8)
        print("BENCH read LUT \(size): \(try ContinuousClock().measure { _ = try CubeLUT(parsing: data) })")
    }
}

/// During a long series the camera sends no live view for many seconds. Live view waits instead of giving up.
@Test func liveViewOutlastsALongSeries() async throws {
    let source = BackendLiveViewSource(camera: MoodyCamera { if (2...25).contains($0) { throw CameraError.busy } }, framesPerSecond: 200, longestPause: .milliseconds(20))
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    try await source.start(onFrame: { _ in continuation.yield(true) }, onAudio: { _ in }, onFailure: { _ in continuation.yield(false) })
    var results: [Bool] = []
    for await result in stream { results.append(result); if results.count == 3 { break } }
    await source.stop()
    #expect(results == [true, true, true])
}

@Test func lostConnectionsEndLiveView() async throws {
    let source = BackendLiveViewSource(camera: MoodyCamera { if $0 > 1 { throw CameraError.connectionLost("cable") } }, framesPerSecond: 200)
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    try await source.start(onFrame: { _ in continuation.yield(true) }, onAudio: { _ in }, onFailure: { _ in continuation.yield(false) })
    var results: [Bool] = []
    for await result in stream { results.append(result); if results.count == 2 { break } }
    await source.stop()
    #expect(results == [true, false])
}

/// A camera without live view, for example in another mode, is reported after a while, but never while it takes photos.
@Test(arguments: [false, true]) func lastingFailuresEndLiveViewOnlyWhenIdle(isWorking: Bool) async throws {
    let source = BackendLiveViewSource(camera: MoodyCamera { if $0 > 1 { throw CameraError.deviceFailure("no live view") } }, framesPerSecond: 200, longestPause: .milliseconds(5), isCameraWorking: { isWorking })
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    try await source.start(onFrame: { _ in continuation.yield(true) }, onAudio: { _ in }, onFailure: { _ in continuation.yield(false) })
    let ended = Task { for await result in stream where !result { return true }; return false }
    try await Task.sleep(for: .seconds(1))
    await source.stop()
    continuation.finish()
    #expect(await ended.value == !isWorking)
}

/// A LUT can make a picture white that has plenty of room, and the other way round. What is clipped is decided by the signal, whatever the scopes show.
@Test func clippingIsMeasuredInTheSignal() throws {
    let processor = try MonitorProcessor()
    var pixels = [UInt8](repeating: 255, count: 64 * 64 * 4)
    for index in 0..<(64 * 64) { for channel in 0..<3 { pixels[index * 4 + channel] = UInt8(index % 64 * 3) } }
    let frame = PixelFrame(width: 64, height: 64, bgra: pixels)
    // Everything above a tenth becomes white.
    try processor.setLUT(CubeLUT(size: 2, rgba: (0..<8).flatMap { corner in [corner & 1, corner >> 1 & 1, corner >> 2].map { $0 == 0 ? Float(0.9) : 20 } + [1] }))
    let signal = try processor.process(VideoFrame(frame), options: AnalysisOptions()).scopes, seen = try processor.process(VideoFrame(frame), options: AnalysisOptions(waveformAfterLUT: true)).scopes
    #expect(signal.clippedFraction == 0 && seen.clippedFraction == 0 && seen.signal == signal.signal && signal.signal == Array(signal.histogram(.luma)))
    #expect(seen.histogram(.luma) != signal.histogram(.luma) && signal.signal.reduce(0, +) == signal.sampleCount)
}
