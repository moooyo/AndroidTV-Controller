// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ATVRemoteKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ATVRemoteKit",
            targets: ["ATVRemoteKit"]
        )
    ],
    targets: [
        .target(
            name: "ATVRemoteKit",
            path: "Sources/ATVRemoteKit",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "ATVRemoteKitTests",
            dependencies: ["ATVRemoteKit"],
            path: "Tests/ATVRemoteKitTests"
        )
    ]
)
