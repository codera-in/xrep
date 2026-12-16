// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "XRepMac",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "XRepMacCore", targets: ["XRepMacCore"]),
        .executable(name: "XRepMac", targets: ["XRepMac"]),
    ],
    targets: [
        .target(
            name: "XRepMacCore",
            path: "Sources/XRepMacCore"
        ),
        .executableTarget(
            name: "XRepMac",
            dependencies: ["XRepMacCore"],
            path: "Sources/XRepMac"
        ),
        .testTarget(
            name: "XRepMacTests",
            dependencies: ["XRepMacCore"],
            path: "Tests/XRepMacTests"
        ),
    ]
)
