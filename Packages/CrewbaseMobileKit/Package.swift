// swift-tools-version: 6.0
import PackageDescription

/// Shared by Crewbase for Mac and Crewbase Mobile (PRD 7.20): the frames the two exchange, pairing,
/// the end-to-end encryption and the relay and same-network transports.
let package = Package(
    name: "CrewbaseMobileKit",
    platforms: [.macOS(.v14), .iOS(.v18)],
    products: [
        .library(name: "CrewbaseMobileKit", targets: ["CrewbaseMobileKit"]),
    ],
    targets: [
        .target(name: "CrewbaseMobileKit"),
        .testTarget(name: "CrewbaseMobileKitTests", dependencies: ["CrewbaseMobileKit"]),
    ]
)
