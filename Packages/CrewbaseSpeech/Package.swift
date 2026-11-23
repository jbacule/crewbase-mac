// swift-tools-version: 6.0
import PackageDescription

/// Speech to text for Crewbase for Mac and Crewbase Mobile (PRD 7.21): live dictation into a composer and
/// audio file transcription, on the device only. `CrewbaseSpeech` uses Apple's Speech framework (both
/// apps); `CrewbaseWhisper` adds downloadable Whisper models through WhisperKit (Mac only, so the phone
/// app doesn't carry it). CrewbaseCore uses both for audio attachments and the `transcribe_file` tool.
let package = Package(
    name: "CrewbaseSpeech",
    platforms: [.macOS(.v14), .iOS(.v18)],
    products: [
        .library(name: "CrewbaseSpeech", targets: ["CrewbaseSpeech"]),
        .library(name: "CrewbaseWhisper", targets: ["CrewbaseWhisper"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", exact: "1.1.1"),
    ],
    targets: [
        .target(name: "CrewbaseSpeech"),
        .target(
            name: "CrewbaseWhisper",
            dependencies: [
                "CrewbaseSpeech",
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        ),
    ]
)
