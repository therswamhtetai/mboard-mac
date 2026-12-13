// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MBoardCore",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "MBoardCore",
            targets: ["MBoardCore"]
        ),
    ],
    targets: [
        .target(
            name: "MBoardCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "MBoardCoreTests",
            dependencies: ["MBoardCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
