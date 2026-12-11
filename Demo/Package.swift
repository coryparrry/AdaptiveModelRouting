// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RoutingDemo",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "RoutingDemo", targets: ["RoutingDemo"]),
        .executable(name: "RoutingWalkthrough", targets: ["RoutingWalkthrough"]),
        .executable(name: "RoutingLocalCheck", targets: ["RoutingLocalCheck"]),
    ],
    dependencies: [.package(name: "AdaptiveModelRouting", path: "..")],
    targets: [
        .target(name: "RoutingDemoSupport", dependencies: [.product(name: "AdaptiveModelRouting", package: "AdaptiveModelRouting")]),
        .executableTarget(name: "RoutingDemo", dependencies: ["RoutingDemoSupport"]),
        .executableTarget(name: "RoutingWalkthrough",
            dependencies: [.product(name: "AdaptiveModelRouting", package: "AdaptiveModelRouting")]),
        .executableTarget(name: "RoutingLocalCheck",
            dependencies: [.product(name: "AdaptiveModelRouting", package: "AdaptiveModelRouting")]),
        .testTarget(name: "RoutingDemoTests", dependencies: ["RoutingDemoSupport"]),
    ],
    swiftLanguageModes: [.v6]
)
