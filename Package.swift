// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AccountMonitor",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MonitorCore", targets: ["MonitorCore"]),
        .executable(name: "AccountMonitor", targets: ["MonitorApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.10.1")
    ],
    targets: [
        .target(name: "MonitorCore"),
        .executableTarget(name: "MonitorApp", dependencies: ["MonitorCore", .product(name: "SwiftTerm", package: "SwiftTerm")]),
        .testTarget(name: "MonitorCoreTests", dependencies: ["MonitorCore"]),
        .testTarget(name: "MonitorAppTests", dependencies: ["MonitorApp"])
    ]
)
