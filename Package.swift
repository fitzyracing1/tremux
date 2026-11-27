// swift-tools-version:5.9
//
// TremuxCore is the platform-independent heart of Tremux: the shell, the
// command parser, the line editor and every built-in command. It has no UIKit
// dependency, so it builds and is unit-tested with plain `swift test` on macOS
// (and Linux). The iOS app in `App/` links it through project.yml (XcodeGen).
import PackageDescription

let package = Package(
    name: "TremuxCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "TremuxCore", targets: ["TremuxCore"]),
    ],
    targets: [
        .target(name: "TremuxCore", path: "Sources/TremuxCore"),
        .testTarget(name: "TremuxCoreTests", dependencies: ["TremuxCore"], path: "Tests/TremuxCoreTests"),
    ]
)
