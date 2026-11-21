// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CrewbaseCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CrewbaseCore", targets: ["CrewbaseCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.10.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", revision: "c0ffca7b7d564aa750203988782d1f9966893a00"),
    ],
    targets: [
        .target(
            name: "CrewbaseCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .testTarget(
            name: "CrewbaseCoreTests",
            dependencies: ["CrewbaseCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
