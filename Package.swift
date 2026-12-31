// swift-tools-version: 6.0
import PackageDescription

// iOS and iPadOS are supported. macOS is listed so that `swift test` runs without a simulator.
let package = Package(
    name: "OwnAppAnalytics",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "OwnAppAnalytics", targets: ["OwnAppAnalytics"])],
    targets: [
        .target(name: "OwnAppAnalytics", resources: [.process("PrivacyInfo.xcprivacy")]),
        .testTarget(name: "OwnAppAnalyticsTests", dependencies: ["OwnAppAnalytics"]),
    ]
)
