// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NimbleCut",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "NimbleCut",
            path: "Sources/NimbleCut",
            linkerSettings: [
                // Wie bei Nimble: SwiftPM trägt sonst „gebaut mit SDK 14“ ein, macOS zeigt dann keinen Glas-Look.
                // 27.0 = SDK des Build-Rechners, nie höher eintragen.
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos",
                              "-Xlinker", "14.0", "-Xlinker", "27.0"])
            ]
        )
    ]
)
