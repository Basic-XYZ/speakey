// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Speakey", platforms: [.macOS(.v15)],
  products: [
    .library(name: "SpeakeyCore", targets: ["SpeakeyCore"]),
    .executable(name: "Speakey", targets: ["SpeakeyApp"]),
  ],
  targets: [
    .target(name: "SpeakeyCore"),
    .executableTarget(name: "SpeakeyApp", dependencies: ["SpeakeyCore"]),
    .testTarget(name: "SpeakeyCoreTests", dependencies: ["SpeakeyCore"]),
  ])
