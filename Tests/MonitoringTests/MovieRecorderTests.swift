import AVFoundation
import CameraCore
import Testing
@testable import Monitoring

private func frame(_ index: Int, width: Int = 320, height: Int = 180) throws -> VideoFrame {
    let level = UInt8(index * 8 % 256)
    return try VideoFrame(PixelFrame(width: width, height: height, bgra: [UInt8](repeating: level, count: width * height * 4)), time: CMTime(value: CMTimeValue(index), timescale: 30))
}

private func temporaryMovie() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mov") }

@Test(arguments: MovieRecorder.Codec.allCases)
func recordsAPlayableMovie(codec: MovieRecorder.Codec) async throws {
    let url = temporaryMovie(), recorder = try MovieRecorder(url: url, codec: codec)
    defer { try? FileManager.default.removeItem(at: url) }
    for index in 0..<30 {
        try recorder.append(frame(index))
        try await Task.sleep(for: .milliseconds(5))
    }
    try recorder.append(frame(3)) // Out of order frames are ignored.
    let summary = try await recorder.finish()
    #expect(summary.frames + summary.dropped == 30)
    let asset = AVURLAsset(url: url), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    #expect(try await track.load(.naturalSize) == CGSize(width: 320, height: 180))
    #expect(abs(try await asset.load(.duration).seconds - 1) < 0.1)
    try recorder.append(frame(40)) // Ignored after the end.
}

@Test func formatChangeEndsTheMovieButKeepsIt() async throws {
    let url = temporaryMovie(), recorder = try MovieRecorder(url: url, codec: .hevc)
    defer { try? FileManager.default.removeItem(at: url) }
    for index in 0..<5 { try recorder.append(frame(index)) }
    #expect(throws: MovieRecorder.RecorderError.sizeChanged) { try recorder.append(frame(6, width: 640, height: 360)) }
    #expect(try await recorder.finish().frames > 0)
    #expect(try await AVURLAsset(url: url).load(.isPlayable))
}

@Test func emptyRecordingLeavesNoFile() async throws {
    let url = temporaryMovie(), recorder = try MovieRecorder(url: url, codec: .hevc)
    await #expect(throws: MovieRecorder.RecorderError.noFrames) { try await recorder.finish() }
    #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test func levelsMatchTheSamples() throws {
    let chunk = try #require(AudioChunk(interleaved: [16384, 0, -3277, 100, 0, 0], time: .zero))
    #expect(abs(chunk.levels.left + 6.02) < 0.01)
    #expect(abs(chunk.levels.right + 50.3) < 0.1)
    #expect(AudioChunk(interleaved: [0, 0], time: .zero)?.levels == AudioLevels(left: -60, right: -60))
}

@Test func soundIsRecordedInSync() async throws {
    let url = temporaryMovie(), recorder = try MovieRecorder(url: url, codec: .hevc, hasAudio: true)
    defer { try? FileManager.default.removeItem(at: url) }
    var tone = TestTone()
    let early = tone.next(count: 1600, time: CMTime(value: -1600, timescale: 48000))
    try recorder.append(try #require(early)) // Before the picture: left out.
    for index in 0..<30 {
        try recorder.append(frame(index))
        let chunk = tone.next(count: 1600, time: CMTime(value: CMTimeValue(index * 1600), timescale: 48000))
        try recorder.append(try #require(chunk))
        try await Task.sleep(for: .milliseconds(5))
    }
    _ = try await recorder.finish()
    let asset = AVURLAsset(url: url), track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let range = try await track.load(.timeRange)
    #expect(abs(range.start.seconds) < 0.05)
    #expect(abs(range.duration.seconds - 1) < 0.1)
}
