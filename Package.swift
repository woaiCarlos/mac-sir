// swift-tools-version: 5.9
import PackageDescription

// The Command Line Tools toolchain ships neither XCTest nor swift-testing,
// so the checks live in a tiny dependency free executable instead.
let package = Package(
    name: "mac-sir",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "RemoteCore", targets: ["RemoteCore"]),
        .executable(name: "remote-cli", targets: ["RemoteCLI"]),
        .executable(name: "remote-selftest", targets: ["RemoteSelfTest"]),
        .executable(name: "mac-sir-hci-daemon", targets: ["RemoteHCIDaemon"]),
        .executable(name: "mac-sir", targets: ["RemoteApp"]),
    ],
    targets: [
        .target(
            name: "RemoteCore",
            resources: [.copy("Resources/Localization")],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("Speech"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
        .executableTarget(name: "RemoteCLI", dependencies: ["RemoteCore"]),
        .executableTarget(name: "RemoteSelfTest", dependencies: ["RemoteCore"]),
        .executableTarget(name: "RemoteHCIDaemon", dependencies: ["RemoteCore"]),
        .executableTarget(name: "RemoteApp", dependencies: ["RemoteCore"]),
    ]
)
