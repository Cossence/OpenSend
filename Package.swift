// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenSend",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "OpenSend", targets: ["OpenSend"]),
        .library(name: "DeviceKit", targets: ["DeviceKit"]),
    ],
    targets: [
        .target(
            name: "DeviceKit",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "OpenSend",
            dependencies: ["DeviceKit"],
            linkerSettings: [.linkedFramework("Quartz")]
        ),
        .testTarget(name: "DeviceKitTests", dependencies: ["DeviceKit"], exclude: ["Fixtures"]),
    ],
    swiftLanguageModes: [.v5]
)
