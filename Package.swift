// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BudsBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "BudsBar", targets: ["BudsBar"])
    ],
    targets: [
        .executableTarget(
            name: "BudsBar",
            path: "Sources/BudsBar",
            exclude: [
                "Resources/Info.plist",
                "Resources/AppIcon.png",
                "Resources/AppIcon.icns"
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "BudsBarTests",
            dependencies: ["BudsBar"],
            path: "Tests/BudsBarTests"
        )
    ]
)
