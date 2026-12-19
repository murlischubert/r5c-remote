import AVFoundation

/// Sound that belongs to the picture: 48 kHz, stereo, 16 bit.
public struct AudioChunk: @unchecked Sendable {
    public static let sampleRate = 48_000.0
    static let format = AudioStreamBasicDescription(
        mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)

    public let buffer: CMSampleBuffer
    public let levels: AudioLevels

    public init?(_ buffer: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return nil }
        var samples = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
        let status = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        guard !samples.isEmpty, status == kCMBlockBufferNoErr else { return nil }
        self.buffer = buffer
        levels = AudioLevels(interleaved: samples)
    }

    public init?(interleaved samples: [Int16], time: CMTime) {
        var block: CMBlockBuffer?, description: CMAudioFormatDescription?, buffer: CMSampleBuffer?, format = Self.format
        let size = samples.count * 2
        guard size > 0,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: size, flags: 0, blockBufferOut: &block) == noErr, let block,
              samples.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }) == noErr,
              CMAudioFormatDescriptionCreate(allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                             extensions: nil, formatDescriptionOut: &description) == noErr, let description,
              CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: samples.count / 2,
                                                                   presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer) == noErr, let buffer
        else { return nil }
        self.init(buffer)
    }
}

/// Peak per channel in dBFS, 0 is full scale.
public struct AudioLevels: Equatable, Sendable {
    public static let floor: Float = -60
    public let left: Float
    public let right: Float

    public init(left: Float, right: Float) {
        self.left = left
        self.right = right
    }

    init(interleaved samples: [Int16]) {
        var peaks: (Int, Int) = (0, 0)
        for index in stride(from: 0, to: samples.count - 1, by: 2) {
            peaks.0 = max(peaks.0, abs(Int(samples[index])))
            peaks.1 = max(peaks.1, abs(Int(samples[index + 1])))
        }
        func decibel(_ peak: Int) -> Float { peak == 0 ? Self.floor : max(Self.floor, 20 * log10(Float(peak) / 32768)) }
        self.init(left: decibel(peaks.0), right: decibel(peaks.1))
    }
}

/// 1 kHz at -20 dBFS, the usual line-up tone. The right channel is 6 dB lower, so the channels can be told apart.
struct TestTone {
    private var position = 0

    /// The samples from the last call until now.
    mutating func next(count: Int, time: CMTime) -> AudioChunk? {
        let samples = (0..<count).flatMap { index -> [Int16] in
            let wave = sin(Double(position + index) * 2 * .pi * 1000 / AudioChunk.sampleRate) * 3277
            return [Int16(wave), Int16(wave / 2)]
        }
        position += count
        return AudioChunk(interleaved: samples, time: time)
    }
}
