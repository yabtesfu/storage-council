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
        .library(
            name: "StorageCouncilUI",
            targets: ["StorageCouncilUI"]
        ),
    ],
    targets: [
        .target(
            name: "StorageCouncilCore",
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .target(
            name: "StorageCouncilUI",
            dependencies: ["StorageCouncilCore"],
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
            name: "StorageCouncilUITests",
            dependencies: ["StorageCouncilUI", "StorageCouncilCore"],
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
