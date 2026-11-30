// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MacFanCurve",
    defaultLocalization: "en",
    platforms: [
        .macOS("15.7")
    ],
    products: [
        .library(name: "SMCKit", targets: ["SMCKit"]),
        .library(name: "MacFanCurveCore", targets: ["MacFanCurveCore"]),
        .executable(name: "MacFanCurveHelper", targets: ["MacFanCurveHelper"]),
        .executable(name: "MacFanCurveApp", targets: ["MacFanCurveApp"]),
    ],
    targets: [
        .target(
            name: "SMCKit",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "MacFanCurveCore",
            dependencies: ["SMCKit"],
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .executableTarget(
            name: "MacFanCurveHelper",
            dependencies: ["MacFanCurveCore", "SMCKit"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .executableTarget(
            name: "MacFanCurveApp",
            dependencies: ["MacFanCurveCore"]
        ),
        .testTarget(
            name: "MacFanCurveTests",
            dependencies: ["MacFanCurveCore", "SMCKit"]
        ),
    ]
)
