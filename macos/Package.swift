// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "BSync",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "BSync", targets: ["BSync"]),
        .library(name: "BSyncCore", targets: ["BSyncCore"])
    ],
    targets: [
        .target(
            name: "BSyncCore",
            path: "Sources/BSyncCore"
        ),
        .executableTarget(
            name: "BSync",
            dependencies: ["BSyncCore"],
            path: "Sources/BSync"
        ),
        .testTarget(
            name: "BSyncTests",
            dependencies: ["BSyncCore"],
            path: "Tests/BSyncTests"
        )
    ]
)
