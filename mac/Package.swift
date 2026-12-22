// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SecondMonitorMac",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CVirtualDisplay", linkerSettings: [.linkedFramework("CoreGraphics")]),
        .target(name: "SecondMonitorCore", dependencies: ["CVirtualDisplay"],
                resources: [.copy("Resources/page.html")]),
        .executableTarget(name: "SecondMonitor", dependencies: ["SecondMonitorCore"]),
        .executableTarget(name: "smbench", dependencies: ["SecondMonitorCore"]),
        .testTarget(name: "SecondMonitorCoreTests", dependencies: ["SecondMonitorCore"]),
    ]
)
