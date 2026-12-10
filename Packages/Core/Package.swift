// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "Core",
    platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10)],
    products: [
        .library(name: "Models", targets: ["Models"]),
        .library(name: "KeyKit", targets: ["KeyKit"]),
        .library(name: "SSHKit", targets: ["SSHKit"]),
        .library(name: "ReconnectKit", targets: ["ReconnectKit"]),
        .library(name: "TmuxKit", targets: ["TmuxKit"]),
        .library(name: "HerdrKit", targets: ["HerdrKit"]),
        .library(name: "TerminalUI", targets: ["TerminalUI"]),
        .library(name: "ToolbarUI", targets: ["ToolbarUI"]),
        .library(name: "VNCKit", targets: ["VNCKit"]),
        .library(name: "LockKit", targets: ["LockKit"]),
        .library(name: "MonitorKit", targets: ["MonitorKit"]),
        .library(name: "SFTPKit", targets: ["SFTPKit"]),
        .library(name: "GitKit", targets: ["GitKit"]),
        .library(name: "VoiceKit", targets: ["VoiceKit"]),
        .library(name: "VTKit", targets: ["VTKit"]),
        .library(name: "BrainKit", targets: ["BrainKit"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/Wellz26/swift-nio-ssh-1.git",
            revision: "6baa1197336d3aa28ff986e79494c62e8fd1bc19"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.5.2"),
        .package(
            url: "https://github.com/bl4ko/royalvnc.git",
            revision: "7cd41cff27e175c12b552dce2812ff78b35eb541"),
    ],
    targets: [
        .target(name: "Models", swiftSettings: strict),
        .target(name: "LockKit", swiftSettings: strict),
        .target(name: "MonitorKit", dependencies: ["TmuxKit"], swiftSettings: strict),
        .target(name: "SFTPKit", swiftSettings: strict),
        .target(name: "GitKit", swiftSettings: strict),
        .target(name: "VoiceKit", swiftSettings: strict),
        .target(
            name: "BrainKit", dependencies: ["Models", "VoiceKit", "MonitorKit", "TmuxKit", "HerdrKit", "GitKit"],
            swiftSettings: strict),
        .binaryTarget(name: "GhosttyVt", path: "Frameworks/GhosttyVt.xcframework"),
        .target(name: "VTKit", dependencies: ["GhosttyVt"], swiftSettings: strict),
        .target(
            name: "KeyKit",
            dependencies: [
                "Models",
                .product(name: "Crypto", package: "swift-crypto"),
            ], swiftSettings: strict),
        .target(
            name: "SSHKit",
            dependencies: [
                "Models",
                "KeyKit",
                "SFTPKit",
                .product(name: "NIOSSH", package: "swift-nio-ssh-1"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ], swiftSettings: strict),
        .target(name: "ReconnectKit", dependencies: ["Models"], swiftSettings: strict),
        .target(name: "TmuxKit", dependencies: ["Models"], swiftSettings: strict),
        .target(name: "HerdrKit", dependencies: ["Models"], swiftSettings: strict),
        .target(
            name: "TerminalUI",
            dependencies: [
                "Models",
                "ToolbarUI",
                "VTKit",
            ], resources: [.copy("Fonts")], swiftSettings: strict),
        .target(name: "ToolbarUI", dependencies: ["Models"], swiftSettings: strict),
        .target(
            name: "VNCKit",
            dependencies: [
                "Models",
                "ReconnectKit",
                .product(name: "RoyalVNCKit", package: "royalvnc"),
            ], swiftSettings: strict),
        .testTarget(name: "ModelsTests", dependencies: ["Models"], swiftSettings: strict),
        .testTarget(name: "LockKitTests", dependencies: ["LockKit"], swiftSettings: strict),
        .testTarget(
            name: "MonitorKitTests", dependencies: ["MonitorKit"], resources: [.copy("Fixtures")], swiftSettings: strict
        ),
        .testTarget(name: "SFTPKitTests", dependencies: ["SFTPKit"], swiftSettings: strict),
        .testTarget(name: "GitKitTests", dependencies: ["GitKit"], swiftSettings: strict),
        .testTarget(
            name: "VoiceKitTests", dependencies: ["VoiceKit"], resources: [.copy("Fixtures")], swiftSettings: strict),
        .testTarget(
            name: "BrainKitTests", dependencies: ["BrainKit"], resources: [.copy("Fixtures")], swiftSettings: strict),
        .testTarget(
            name: "VTKitTests", dependencies: ["VTKit"], resources: [.copy("Fixtures")], swiftSettings: strict),
        .testTarget(name: "KeyKitTests", dependencies: ["KeyKit"], swiftSettings: strict),
        .testTarget(
            name: "SSHKitTests",
            dependencies: ["SSHKit", .product(name: "NIOEmbedded", package: "swift-nio")],
            swiftSettings: strict),
        .testTarget(name: "ReconnectKitTests", dependencies: ["ReconnectKit"], swiftSettings: strict),
        .testTarget(name: "TmuxKitTests", dependencies: ["TmuxKit"], swiftSettings: strict),
        .testTarget(
            name: "HerdrKitTests", dependencies: ["HerdrKit"], resources: [.copy("Fixtures")], swiftSettings: strict),
        .testTarget(name: "ToolbarUITests", dependencies: ["ToolbarUI"], swiftSettings: strict),
        .testTarget(name: "TerminalUITests", dependencies: ["TerminalUI"], swiftSettings: strict),
        .testTarget(name: "VNCKitTests", dependencies: ["VNCKit"], swiftSettings: strict),
    ]
)
