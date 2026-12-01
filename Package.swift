// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Bezel",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Bezel",
            path: "Sources/Bezel",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("ScriptingBridge"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
