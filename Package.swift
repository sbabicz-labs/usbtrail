// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "usbtrail",
    platforms: [.macOS(.v13)],
    targets: [
        .systemLibrary(name: "CPCap"),
        .executableTarget(name: "usbtrail", dependencies: ["CPCap"]),
        .testTarget(name: "USBTrailTests", dependencies: ["usbtrail"]),
    ]
)
