// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FantasticVideoCompressor",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "FantasticVideoCompressor", path: "Sources/FantasticVideoCompressor")
    ]
)
