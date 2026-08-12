// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NotchDeck",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Real VT100/xterm emulation for the Terminal tab. Pinned to main
        // because that is the branch this integration was written against;
        // swap to `from: "1.2.0"` if you'd rather pin a release.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", branch: "main")
    ],
    targets: [
        .executableTarget(
            name: "NotchDeck",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/NotchDeck",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Combine"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("LocalAuthentication"),
                .linkedFramework("EventKit"),
                .linkedFramework("Accelerate"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreGraphics")
            ]
        )
    ]
)
