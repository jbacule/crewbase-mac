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
    ],
    targets: [
        .target(
            name: "CrewbaseCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "CrewbaseCoreTests",
            dependencies: ["CrewbaseCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
