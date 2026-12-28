// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Handsaloud",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Handsaloud", targets: ["HandsaloudApp"]),
        .library(name: "HandsaloudCore", targets: ["HandsaloudCore"]),
    ],
    targets: [
        // Agent, OpenRouter client and safety rules. No system access, fully testable.
        .target(name: "HandsaloudCore"),
        // Eyes, hands, ears and voice, built on Apple frameworks.
        .target(
            name: "HandsaloudMac",
            dependencies: ["HandsaloudCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The orb, the reach overlay and the windows.
        .executableTarget(
            name: "HandsaloudApp",
            dependencies: ["HandsaloudCore", "HandsaloudMac"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "HandsaloudCoreTests", dependencies: ["HandsaloudCore"]),
        .testTarget(name: "HandsaloudMacTests", dependencies: ["HandsaloudCore", "HandsaloudMac"]),
    ]
)
