// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Nisse",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "NisseCore",
            targets: ["NisseCore"]
        ),
        .executable(
            name: "NisseFanHelper",
            targets: ["NisseFanHelper"]
        ),
        .executable(
            name: "NisseApp",
            targets: ["NisseApp"]
        )
    ],
    targets: [
        .target(
            name: "NisseCore",
            path: "Sources/NisseCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "NisseFanHelper",
            dependencies: ["NisseCore"],
            path: "Sources/NisseFanHelper"
        ),
        .executableTarget(
            name: "NisseApp",
            dependencies: ["NisseCore"],
            path: "Sources/NisseApp"
        ),
        .testTarget(
            name: "NisseCoreTests",
            dependencies: ["NisseCore"],
            path: "Tests/NisseCoreTests"
        )
    ]
)
