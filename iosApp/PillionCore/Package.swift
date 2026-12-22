// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PillionCore",
    platforms: [
        .iOS(.v15),
        .macOS(.v14),
    ],
    products: [
        .library(name: "PillionCore", targets: ["PillionCore"]),
    ],
    targets: [
        .target(
            name: "CJPEGTurbo",
            exclude: [
                "jccolext.c",
                "jstdhuff.c",
                "LICENSE.md",
                "README.ijg",
            ],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("."),
                .define("NDEBUG", .when(configuration: .release)),
                .unsafeFlags(["-O3"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "PillionCore",
            dependencies: ["CJPEGTurbo"]
        ),
        .executableTarget(
            name: "PillionBench",
            dependencies: ["PillionCore"]
        ),
        .testTarget(
            name: "PillionCoreTests",
            dependencies: ["PillionCore"]
        ),
    ]
)
