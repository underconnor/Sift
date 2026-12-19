// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sift",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sift", targets: ["SiftApp"]),
        .executable(name: "sift-mcp", targets: ["SiftMCP"]),
        .executable(name: "sift-speakers", targets: ["SiftSpeakerHelper"]),
        .library(name: "SiftCore", targets: ["SiftCore"]),
        .library(name: "SiftCapture", targets: ["SiftCapture"]),
        .library(name: "SiftTranscription", targets: ["SiftTranscription"])
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1")
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "SiftCore", dependencies: ["CSQLite"]),
        .target(name: "SiftCapture", dependencies: ["SiftCore"]),
        .target(name: "SiftTranscription", dependencies: ["SiftCore"]),
        .target(name: "SiftSummary", dependencies: ["SiftCore"]),
        .target(name: "SiftLocal", dependencies: ["SiftCore", .product(name: "WhisperKit", package: "argmax-oss-swift")]),
        .target(name: "SiftSpeakers", dependencies: ["SiftCore", .product(name: "SpeakerKit", package: "argmax-oss-swift"), .product(name: "WhisperKit", package: "argmax-oss-swift")]),
        .executableTarget(name: "SiftSpeakerHelper", dependencies: ["SiftSpeakers"]),
        .executableTarget(name: "SiftApp", dependencies: ["SiftCore", "SiftCapture", "SiftTranscription", "SiftSummary", "SiftLocal", "SiftSpeakers"]),
        .executableTarget(name: "SiftMCP", dependencies: ["SiftCore"]),
        .testTarget(name: "SiftCoreTests", dependencies: ["SiftCore"]),
        .testTarget(name: "SiftCaptureTests", dependencies: ["SiftCapture"]),
        .testTarget(name: "SiftTranscriptionTests", dependencies: ["SiftTranscription"]),
        .testTarget(name: "SiftAppTests", dependencies: ["SiftApp"]),
        .testTarget(name: "SiftSummaryTests", dependencies: ["SiftSummary"]),
        .testTarget(name: "SiftLocalTests", dependencies: ["SiftLocal"]),
        .testTarget(name: "SiftSpeakersTests", dependencies: ["SiftSpeakers"])
    ],
    swiftLanguageModes: [.v5]
)
