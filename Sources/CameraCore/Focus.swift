import CoreGraphics
import Foundation

/// One of the frames the camera draws where it focuses, in parts of the picture from 0 to 1, from the top left.
public struct FocusFrame: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Where the camera looks, or a subject it has found: white on the camera.
        case area
        /// Sharp after focusing once: green on the camera.
        case focused
        /// Followed while it moves: blue on the camera.
        case tracked
    }

    public let rect: CGRect
    public let state: State

    public init(rect: CGRect, state: State) {
        self.rect = rect
        self.state = state
    }

    /// Reads the list of libgphoto2: “x,y,width,height,state,kind” for each frame, separated by “;”, in pixels of the sensor.
    public static func list(_ text: String, sensor: CGSize) -> [FocusFrame] {
        guard sensor.width > 0, sensor.height > 0 else { return [] }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let frames = text.split(separator: ";").compactMap { part -> FocusFrame? in
            let numbers = part.split(separator: ",").compactMap { Double($0) }
            guard numbers.count >= 5, numbers[2] > 0, numbers[3] > 0, let state = state(Int(numbers[4])) else { return nil }
            let rect = CGRect(x: numbers[0] / sensor.width, y: numbers[1] / sensor.height, width: numbers[2] / sensor.width, height: numbers[3] / sensor.height).intersection(whole)
            return rect.isEmpty ? nil : FocusFrame(rect: rect, state: state)
        }
        // Some cameras list every zone they could use, up to 143 of them. Only those that found something say anything then.
        let areas = frames.count { $0.state == .area }
        return areas > 9 ? frames.filter { $0.state != .area } : frames
    }

    /// The bits that libgphoto2 describes. Zones that are idle have none of them.
    private static func state(_ bits: Int) -> State? { bits & 0x04 != 0 ? .tracked : bits & 0x01 != 0 ? .focused : bits & 0x30 != 0 ? .area : nil }
}

/// Facts about EOS cameras that the driver does not tell.
public enum EOSModel {
    /// Pixels of a whole photo. Focus frames and touches are given in them. `nil` for a camera nobody has looked up: better no frame than one in the wrong place.
    public static func sensor(_ model: String) -> CGSize? {
        let name = displayName(model).replacingOccurrences(of: "Canon ", with: "")
        return sensors.first { $0.names.contains(name) }?.size
    }

    private static let sensors: [(names: Set<String>, size: CGSize)] = [
        (["EOS R5 C", "EOS R5", "EOS R5 Mark II"], CGSize(width: 8192, height: 5464)),
        (["EOS R"], CGSize(width: 6720, height: 4480)),
        (["EOS RP"], CGSize(width: 6240, height: 4160)),
        (["EOS R6"], CGSize(width: 5472, height: 3648)),
        (["EOS R7", "EOS R6 Mark III"], CGSize(width: 6960, height: 4640)),
        (["EOS R1", "EOS R3", "EOS R6 Mark II", "EOS R8", "EOS R10", "EOS R50", "EOS R50 V", "EOS R100"], CGSize(width: 6000, height: 4000)),
    ]

    /// The name on the camera, where libgphoto2 writes it differently.
    public static func displayName(_ model: String) -> String { names[model] ?? model }

    private static let names = [
        "Canon EOS 5Rm2": "Canon EOS R5 Mark II", "Canon EOS R6m2": "Canon EOS R6 Mark II", "Canon EOS M50m2": "Canon EOS M50 Mark II", "Canon EOS 6d Mark II": "Canon EOS 6D Mark II",
        "Canon EOS 7D MarkII": "Canon EOS 7D Mark II", "Canon EOS 1D X MarkII": "Canon EOS 1D X Mark II", "Canon EOS 1D X MarkIII": "Canon EOS 1D X Mark III",
    ]
}

/// How the camera opens and closes its shutter, from the names of libgphoto2.
public enum ShutterType {
    public static let key = SettingKey(rawValue: "shuttertype")
    public static let firstCurtain = "Electronic 1st curtain", electronic = "Electronic"
    /// libgphoto2 has no name for the third value, because nobody has confirmed it. The R5 C has three modes, and the other two are known.
    public static let mechanical = "Unknown value 0002"
    public static let names = [mechanical: "Mechanical"]
}
