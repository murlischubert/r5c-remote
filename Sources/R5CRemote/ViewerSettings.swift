import CameraCore
import Foundation

enum FrameGuide: String, CaseIterable, Codable, Identifiable {
    case off = "Off", scope = "2.39:1", flat = "1.85:1", hd = "16:9", classic = "4:3", square = "1:1", vertical = "9:16"
    case photo = "3:2", portrait = "4:5", tall = "3:4", page = "A4"
    var id: Self { self }

    /// Photographers and filmers think in other formats. Both sides together where the side is open.
    static func choices(for mode: CameraMode?) -> [FrameGuide] {
        switch mode {
        case .photo: [.off, .portrait, .tall, .page, .square, .photo, .hd, .vertical]
        case .video: [.off, .scope, .flat, .hd, .classic, .square, .portrait, .vertical]
        case nil: allCases
        }
    }

    var ratio: Double? {
        switch self {
        case .off: nil
        case .scope: 2.39
        case .flat: 1.85
        case .hd: 16 / 9
        case .classic: 4 / 3
        case .square: 1
        case .vertical: 9 / 16
        case .photo: 3 / 2
        case .portrait: 4 / 5
        case .tall: 3 / 4
        case .page: 210 / 297
        }
    }
}

enum ViewerZoom: String, CaseIterable, Codable, Identifiable {
    case fit = "Fit", full = "1:1", double = "2:1"
    var id: Self { self }
}

struct ViewerSettings: Codable, Equatable {
    static let desqueezeFactors = [1, 1.33, 1.5, 1.8, 2]

    var guide = FrameGuide.off
    var safeAreas = false
    var thirds = false
    var crosshair = false
    var desqueeze = 1.0
    var zoom = ViewerZoom.fit
    var mirrored = false
    var upsideDown = false

    /// Where the picture sits in the view, in points with the origin at the top left.
    /// Renderer and overlays share this, so guides always match the picture.
    func imageRect(image: CGSize, view: CGSize, backingScale: Double, pan: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, view.width > 0, view.height > 0, backingScale > 0 else { return .zero }
        let width = image.width * desqueeze
        let scale = switch zoom {
        case .fit: min(view.width / width, view.height / image.height)
        case .full: 1 / backingScale
        case .double: 2 / backingScale
        }
        let size = CGSize(width: width * scale, height: image.height * scale)
        let limit = CGSize(width: max(0, (size.width - view.width) / 2), height: max(0, (size.height - view.height) / 2))
        let x = min(limit.width, max(-limit.width, pan.width)), y = min(limit.height, max(-limit.height, pan.height))
        return CGRect(x: (view.width - size.width) / 2 + x, y: (view.height - size.height) / 2 + y, width: size.width, height: size.height)
    }

    /// The largest rectangle of the guide's aspect ratio inside the picture.
    func guideRect(in picture: CGRect) -> CGRect? {
        guard let ratio = guide.ratio, picture.width > 0, picture.height > 0 else { return nil }
        let size = ratio > picture.width / picture.height
            ? CGSize(width: picture.width, height: picture.width / ratio)
            : CGSize(width: picture.height * ratio, height: picture.height)
        return CGRect(x: picture.midX - size.width / 2, y: picture.midY - size.height / 2, width: size.width, height: size.height)
    }
}
