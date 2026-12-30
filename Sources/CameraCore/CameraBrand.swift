import Foundation

/// Who made a camera on the USB cable. Canon EOS has everything, the others the basics: settings, release, photos and, if the driver has it, live view.
public enum CameraBrand: String, CaseIterable, Sendable {
    case canon = "Canon", nikon = "Nikon", sony = "Sony", fujifilm = "Fujifilm"

    /// From the name libgphoto2 gives a camera, for example “Sony ILCE-7M4 (PC Control)” or “Fuji Fujifilm X-T5”. `nil` for everything the app does not control.
    public init?(model: String) {
        if model.hasPrefix("Canon EOS") { self = .canon } else if model.hasPrefix("Nikon ") { self = .nikon } else if model.hasPrefix("Sony ") { self = .sony }
        else if model.hasPrefix("Fuji") { self = .fujifilm } else { return nil }
    }

    /// Which of several connected cameras is meant: the R5 C before everything else, then the other EOS, then the rest. Lower comes first.
    public static func rank(_ model: String) -> Int { model.hasPrefix("Canon EOS R5 C") ? 0 : CameraBrand(model: model) == .canon ? 1 : 2 }

    /// Tried without a real camera so far, and with the basic functions only.
    public var isExperimental: Bool { self != .canon }

    /// The photo is only in the memory of the camera until a computer has fetched it, whatever its card has.
    public var handsOverPhotos: Bool { self == .sony || self == .fujifilm }

    /// Without the words the driver adds for itself.
    public func displayName(_ model: String) -> String {
        var name = model
        if let mark = name.firstIndex(of: "(") { name = String(name[..<mark]).trimmingCharacters(in: .whitespaces) }
        if name.hasPrefix("Fuji Fujifilm ") { name = String(name.dropFirst(5)) } else if name.hasPrefix("Fuji ") { name = "Fujifilm " + name.dropFirst(5) }
        return name
    }

    /// What has to be set on the camera so that it can be controlled at all.
    public var usbHint: String {
        switch self {
        case .canon: "Turn the switch of an R5 C to PHOTO."
        case .nikon: "A Nikon needs no special USB setting. Close NX Tether and other programs that hold it."
        case .sony: "On a Sony, set USB Connection Mode to Remote Shooting (PC Remote), and Still Img. Save Dest. to PC+Camera."
        case .fujifilm: "On a Fujifilm, set the connection mode to USB Tether Shooting Auto."
        }
    }

    /// The camera is there, but as a card reader. Then the driver finds it under a name that says so.
    public static func isStorage(_ model: String) -> Bool { ["(MTP", "(Mass Storage", "(UMS"].contains { model.contains($0) } }
}
