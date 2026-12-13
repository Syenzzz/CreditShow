// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CreditShowMac",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "CreditShowCore", targets: ["CreditShowCore"]),
        .executable(name: "CreditShow", targets: ["CreditShowMac"]),
        .executable(name: "CreditShowStatusLineBridge", targets: ["CreditShowStatusLineBridge"])
    ],
    targets: [
        .target(
            name: "CreditShowCore",
            path: "Sources/CreditShowCore"
        ),
        .executableTarget(
            name: "CreditShowStatusLineBridge",
            dependencies: ["CreditShowCore"],
            path: "Sources/CreditShowStatusLineBridge"
        ),
        .executableTarget(
            name: "CreditShowMac",
            dependencies: ["CreditShowCore"],
            path: "Sources/CreditShowMac"
        ),
        .testTarget(
            name: "CreditShowCoreTests",
            dependencies: ["CreditShowCore"],
            path: "Tests/CreditShowCoreTests"
        )
    ]
)
