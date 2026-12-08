// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AccountMonitor",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MonitorCore", targets: ["MonitorCore"]),
        .executable(name: "AccountMonitor", targets: ["MonitorApp"])
    ],
    targets: [
        .target(name: "MonitorCore"),
        .executableTarget(name: "MonitorApp", dependencies: ["MonitorCore"]),
        .testTarget(name: "MonitorCoreTests", dependencies: ["MonitorCore"]),
        .testTarget(name: "MonitorAppTests", dependencies: ["MonitorApp"])
    ]
)
