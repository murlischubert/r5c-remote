// swift-tools-version: 6.2
import PackageDescription

// Pixel loops are too slow without optimisation, also when testing.
let optimized: [SwiftSetting] = [.unsafeFlags(["-O"], .when(configuration: .debug))]

let package = Package(
    name: "R5CRemote",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "CameraCore", swiftSettings: optimized),
        .target(name: "Monitoring", dependencies: ["CameraCore"], swiftSettings: optimized),
        .target(name: "FilmScan", dependencies: ["CameraCore"], swiftSettings: optimized),
        .target(name: "Merging", dependencies: ["CameraCore", "FilmScan"], swiftSettings: optimized),
        .target(name: "USBLink", dependencies: ["CameraCore"]),
        .target(name: "BrowserRemote", dependencies: ["CameraCore"]),
        .systemLibrary(name: "CGPhoto2", pkgConfig: "libgphoto2", providers: [.brew(["libgphoto2", "pkgconf"])]),
        .target(name: "GPhotoBridge", dependencies: ["CGPhoto2", "CameraCore", "USBLink"]),
        .executableTarget(name: "r5c-usb-helper", dependencies: ["GPhotoBridge", "USBLink"]),
        .executableTarget(name: "R5CRemote", dependencies: ["CameraCore", "FilmScan", "Merging", "Monitoring", "USBLink", "BrowserRemote"]),
        .testTarget(name: "CameraCoreTests", dependencies: ["CameraCore"]),
        .target(name: "BrowserRemoteFakes", dependencies: ["BrowserRemote", "CameraCore"], path: "Tests/BrowserRemoteFakes"),
        .testTarget(name: "BrowserRemoteTests", dependencies: ["BrowserRemote", "BrowserRemoteFakes"]),
        .testTarget(name: "MonitoringTests", dependencies: ["Monitoring"]),
        .testTarget(name: "FilmScanTests", dependencies: ["FilmScan", "CameraCore"]),
        .testTarget(name: "MergingTests", dependencies: ["Merging", "CameraCore", "FilmScan"]),
        .testTarget(name: "USBTests", dependencies: ["CameraCore", "USBLink", "GPhotoBridge", "CGPhoto2", "r5c-usb-helper"]),
        .testTarget(name: "R5CRemoteTests", dependencies: ["R5CRemote", "BrowserRemoteFakes"]),
    ]
)
