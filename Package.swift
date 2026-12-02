// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sift",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sift", targets: ["SiftApp"]),
        .executable(name: "sift-mcp", targets: ["SiftMCP"]),
        .library(name: "SiftCore", targets: ["SiftCore"]),
        .library(name: "SiftCapture", targets: ["SiftCapture"]),
        .library(name: "SiftTranscription", targets: ["SiftTranscription"])
    ],
    targets: [
        .target(name: "SiftCore"),
        .target(name: "SiftCapture", dependencies: ["SiftCore"]),
        .target(name: "SiftTranscription", dependencies: ["SiftCore"]),
        .executableTarget(name: "SiftApp", dependencies: ["SiftCore", "SiftCapture", "SiftTranscription"]),
        .executableTarget(name: "SiftMCP", dependencies: ["SiftCore"]),
        .testTarget(name: "SiftCoreTests", dependencies: ["SiftCore"]),
        .testTarget(name: "SiftCaptureTests", dependencies: ["SiftCapture"]),
        .testTarget(name: "SiftTranscriptionTests", dependencies: ["SiftTranscription"]),
        .testTarget(name: "SiftAppTests", dependencies: ["SiftApp"])
    ],
    swiftLanguageModes: [.v5]
)
