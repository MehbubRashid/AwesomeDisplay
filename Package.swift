// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "awesome-display",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AwesomeDisplayCore", targets: ["AwesomeDisplayCore"]),
        .executable(name: "awesomedisplay", targets: ["awesomedisplay"]),
        .executable(name: "AwesomeDisplayApp", targets: ["AwesomeDisplayApp"]),
    ],
    targets: [
        // Declarations for Apple private classes/structs that have no public header.
        .target(
            name: "CAwesomeDisplay",
            publicHeadersPath: "include"
        ),
        // Swift 5 language mode on purpose: this target is mostly unsafe C
        // interop (dlsym function pointers, IOKit handles, raw buffers) where
        // strict concurrency checking costs more than it buys. Thread safety
        // is enforced explicitly instead -- see DDCController's serial queue.
        .target(
            name: "AwesomeDisplayCore",
            dependencies: ["CAwesomeDisplay"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreDisplay"),
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
            ]
        ),
        .executableTarget(
            name: "awesomedisplay",
            dependencies: ["AwesomeDisplayCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The menu-bar app. Being resident is the point: gamma dimming and
        // virtual displays only last as long as the process that set them, so
        // the app can hold what the CLI cannot.
        .executableTarget(
            name: "AwesomeDisplayApp",
            dependencies: ["AwesomeDisplayCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .testTarget(
            name: "AwesomeDisplayCoreTests",
            dependencies: ["AwesomeDisplayCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
