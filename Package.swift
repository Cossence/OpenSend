// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenSend",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "OpenSend", targets: ["OpenSend"]),
        .library(name: "DeviceKit", targets: ["DeviceKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    ],
    targets: [
        .target(
            name: "DeviceKit",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "OpenSend",
            dependencies: ["DeviceKit", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.linkedFramework("Quartz")]
        ),
        .testTarget(name: "DeviceKitTests", dependencies: ["DeviceKit"], exclude: ["Fixtures"]),
    ],
    swiftLanguageModes: [.v5]
)
