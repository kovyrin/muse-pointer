// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MusePointer",
    platforms: [.macOS(.v13)],
    targets: [
        // Packet decoding, signal processing and the pointer logic. No AppKit, no Bluetooth.
        .target(name: "MusePointerCore"),
        // The menu-bar app: CoreBluetooth link, overlay window, clicks and scrolling.
        .executableTarget(name: "MusePointer", dependencies: ["MusePointerCore"]),
        .testTarget(
            name: "MusePointerCoreTests",
            dependencies: ["MusePointerCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
