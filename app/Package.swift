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
        .executableTarget(
            name: "PicoSpot",
            path: "Sources/PicoSpot",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("Security"),
                .linkedFramework("Carbon"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Network"),
            ]
        ),
        .testTarget(
            name: "PicoSpotTests",
            dependencies: ["PicoSpot"],
            path: "Tests/PicoSpotTests"
        ),
    ]
)
