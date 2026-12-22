// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "StorageCouncilCore",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(
            name: "StorageCouncilCore",
            targets: ["StorageCouncilCore"]
        ),
    ],
    targets: [
        .target(
            name: "StorageCouncilCore",
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .executableTarget(
            name: "council-scan",
            dependencies: ["StorageCouncilCore"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .testTarget(
            name: "StorageCouncilCoreTests",
            dependencies: ["StorageCouncilCore"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
    ]
)
