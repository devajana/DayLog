// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DayLogCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DayLogCore", targets: ["DayLogCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "DayLogCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "DayLogCoreTests",
            dependencies: ["DayLogCore"]
        ),
    ]
)
