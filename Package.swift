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
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("EventKit"),
                .linkedFramework("Vision"),
                .linkedFramework("PDFKit"),
                .linkedFramework("Security"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .testTarget(
            name: "BezelTests",
            dependencies: ["Bezel"],
            path: "Tests/BezelTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
