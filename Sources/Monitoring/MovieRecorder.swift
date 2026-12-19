import AVFoundation

/// Records the incoming picture to a QuickTime movie, without LUT and aids.
/// Written in fragments, so a crash or power loss costs a few seconds at most.
public final class MovieRecorder: @unchecked Sendable {
    public enum Codec: String, CaseIterable, Codable, Identifiable, Sendable {
        case hevc = "HEVC", proRes = "ProRes 422 LT"
        public var id: Self { self }
        var type: AVVideoCodecType { self == .hevc ? .hevc : .proRes422LT }
    }

    public struct Summary: Equatable, Sendable {
        public let duration: Double
        public let frames: Int
        /// Frames the encoder had no time for.
        public let dropped: Int
    }

    public enum RecorderError: Error, Equatable, LocalizedError {
        case sizeChanged, noFrames, writing(String)
        public var errorDescription: String? {
            switch self {
            case .sizeChanged: "The picture format changed, so the recording was stopped. The movie up to that point is saved."
            case .noFrames: "Nothing was recorded, because no picture arrived."
            case .writing(let reason): "The movie could not be written: \(reason)"
            }
        }
    }

    public let url: URL
    private let codec: Codec
    private let writer: AVAssetWriter
    private let lock = NSLock()
    private let hasAudio: Bool
    private var input: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var size = (width: 0, height: 0)
    private var first = CMTime.invalid
    private var last = CMTime.invalid
    private var frames = 0
    private var dropped = 0
    private var isClosed = false

    public init(url: URL, codec: Codec, hasAudio: Bool = false) throws {
        self.url = url
        self.hasAudio = hasAudio
        self.codec = codec
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
    }

    /// Call with frames in order, from one thread at a time. Frames after `finish` are ignored.
    public func append(_ frame: VideoFrame) throws {
        try lock.withLock {
            guard !isClosed, frame.time.isValid else { return }
            if input == nil { try start(with: frame) }
            guard let input, let adaptor else { return }
            guard size == (frame.width, frame.height) else { throw RecorderError.sizeChanged }
            guard !last.isValid || frame.time > last else { return }
            guard input.isReadyForMoreMediaData else {
                dropped += 1
                return
            }
            guard adaptor.append(frame.pixelBuffer, withPresentationTime: frame.time) else { throw failure }
            last = frame.time
            frames += 1
        }
    }

    /// Sound before the first frame is left out, so both tracks start together.
    public func append(_ chunk: AudioChunk) throws {
        try lock.withLock {
            guard !isClosed, let audioInput, first.isValid, CMSampleBufferGetPresentationTimeStamp(chunk.buffer) >= first, audioInput.isReadyForMoreMediaData else { return }
            guard audioInput.append(chunk.buffer) else { throw failure }
        }
    }

    public func finish() async throws -> Summary {
        let hasFrames = lock.withLock {
            isClosed = true
            input?.markAsFinished()
            audioInput?.markAsFinished()
            return frames > 0
        }
        guard hasFrames else {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            throw RecorderError.noFrames
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw failure }
        return Summary(duration: (last - first).seconds, frames: frames, dropped: dropped)
    }

    private var failure: RecorderError { .writing(writer.error?.localizedDescription ?? "unknown reason") }

    private func start(with frame: VideoFrame) throws {
        // Encoders need even dimensions.
        let width = frame.width & ~1, height = frame.height & ~1
        var settings: [String: Any] = [AVVideoCodecKey: codec.type, AVVideoWidthKey: width, AVVideoHeightKey: height]
        if codec == .hevc {
            // About 25 Mbit/s for HD and 100 Mbit/s for UHD.
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: max(4_000_000, width * height * 12), AVVideoAllowFrameReorderingKey: false]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw RecorderError.writing("unsupported picture format") }
        writer.add(input)
        if hasAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioChunk.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000,
            ])
            audio.expectsMediaDataInRealTime = true
            guard writer.canAdd(audio) else { throw RecorderError.writing("unsupported sound format") }
            writer.add(audio)
            audioInput = audio
        }
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.startWriting() else { throw failure }
        writer.startSession(atSourceTime: frame.time)
        first = frame.time
        size = (frame.width, frame.height)
        self.input = input
    }
}
