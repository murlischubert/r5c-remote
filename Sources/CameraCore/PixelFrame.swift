/// An image in BGRA8 without row padding.
public struct PixelFrame: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let bgra: [UInt8]

    public init(width: Int, height: Int, bgra: [UInt8]) {
        precondition(width > 0 && height > 0 && bgra.count == width * height * 4, "Buffer size does not match image size")
        self.width = width
        self.height = height
        self.bgra = bgra
    }
}
