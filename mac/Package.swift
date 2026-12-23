// swift-tools-version:5.10
import Foundation
import PackageDescription

// The packer written in Blood is used when it has been built (build.sh does it
// when Blood is installed). Without it the app uses Apple's compression.
let lib = Context.packageDirectory + "/blood/lib"
let blood = FileManager.default.fileExists(atPath: lib + "/libtiles.a")

let package = Package(
    name: "SecondMonitorMac",
    platforms: [.macOS(blood ? "15.0" : "14.0")],
    targets: [
        .target(name: "CVirtualDisplay", linkerSettings: [.linkedFramework("CoreGraphics")]),
        .target(name: "CBloodTiles"),
        .target(name: "SecondMonitorCore", dependencies: ["CVirtualDisplay", "CBloodTiles"],
                resources: [.copy("Resources/page.html")],
                swiftSettings: blood ? [.define("BLOOD")] : [],
                linkerSettings: blood ? [.unsafeFlags(["-L" + lib, "-ltiles"])] : []),
        .executableTarget(name: "SecondMonitor", dependencies: ["SecondMonitorCore"]),
        .executableTarget(name: "smbench", dependencies: ["SecondMonitorCore"]),
        .testTarget(name: "SecondMonitorCoreTests", dependencies: ["SecondMonitorCore"]),
    ]
)
