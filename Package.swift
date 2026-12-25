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
        .library(
            name: "StorageCouncilCleanup",
            targets: ["StorageCouncilCleanup"]
        ),
        .library(
            name: "StorageCouncilAlerts",
            targets: ["StorageCouncilAlerts"]
        ),
        .library(
            name: "StorageCouncilAdvisor",
            targets: ["StorageCouncilAdvisor"]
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
            dependencies: ["StorageCouncilCore", "StorageCouncilCleanup", "StorageCouncilAlerts", "StorageCouncilAdvisor"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        // Kept apart from StorageCouncilCore so the scanner has no removal API.
        .target(
            name: "StorageCouncilCleanup",
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .target(
            name: "StorageCouncilAlerts",
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .target(
            name: "StorageCouncilAdvisor",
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
            dependencies: ["StorageCouncilUI", "StorageCouncilCore", "StorageCouncilCleanup", "StorageCouncilAlerts", "StorageCouncilAdvisor"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .testTarget(
            name: "StorageCouncilCleanupTests",
            dependencies: ["StorageCouncilCleanup"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .testTarget(
            name: "StorageCouncilAlertsTests",
            dependencies: ["StorageCouncilAlerts"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .testTarget(
            name: "StorageCouncilAdvisorTests",
            dependencies: ["StorageCouncilAdvisor"],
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
