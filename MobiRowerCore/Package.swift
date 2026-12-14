// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MobiRowerCore",
    platforms: [.iOS(.v17), .macOS(.v14), .watchOS("10.0")],
    products: [
        .library(name: "MobiRowerCore", targets: ["MobiRowerCore"]),
    ],
    targets: [
        .target(
            name: "MobiRowerCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "MobiRowerCoreTests",
            dependencies: ["MobiRowerCore"]
        ),
    ]
)