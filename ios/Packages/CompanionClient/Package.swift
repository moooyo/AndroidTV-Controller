// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CompanionClient",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "CompanionClient",
            targets: ["CompanionClient"]
        )
    ],
    targets: [
        .target(
            name: "CompanionClient",
            path: "Sources/CompanionClient",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "CompanionClientTests",
            dependencies: ["CompanionClient"],
            path: "Tests/CompanionClientTests"
        )
    ]
)
