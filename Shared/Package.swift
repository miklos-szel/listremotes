// swift-tools-version:5.10
import PackageDescription

// Shared code consumed by the main app. The Rclone.xcframework is produced
// by Scripts/build-rclone-framework.sh and declared here as a binary target
// so this package compiles standalone.
let package = Package(
    name: "ListremotesShared",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        .library(name: "ListremotesShared", targets: ["ListremotesShared"]),
    ],
    targets: [
        .binaryTarget(
            name: "Rclone",
            path: "../Frameworks/Rclone.xcframework"
        ),
        .target(
            name: "ListremotesShared",
            dependencies: ["Rclone"],
            path: "Sources/ListremotesShared"
        ),
    ]
)
