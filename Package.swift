// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "mbcc",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "mbcc")]
)
