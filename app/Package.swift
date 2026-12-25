// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PicoSpot",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "PicoSpot", targets: ["PicoSpot"]),
    ],
    targets: [
        .systemLibrary(
            name: "CPicoSpotCore",
            path: "Sources/CPicoSpotCore"
        ),
        .executableTarget(
            name: "PicoSpot",
            dependencies: ["CPicoSpotCore"],
            path: "Sources/PicoSpot",
            linkerSettings: [
                .unsafeFlags([
                    "-L../core/target/release",
                    "-L../core/target/debug",
                    "-lpicospot_core",
                ]),
                .linkedFramework("AppKit"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("Security"),
                .linkedFramework("Carbon"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Network"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .testTarget(
            name: "PicoSpotTests",
            dependencies: ["PicoSpot"],
            path: "Tests/PicoSpotTests"
        ),
    ]
)
