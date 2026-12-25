// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RelayShelf",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "RelayShelfCore", targets: ["RelayShelfCore"]),
        .executable(name: "RelayShelf", targets: ["RelayShelf"])
    ],
    targets: [
        .target(
            name: "RelayShelfCore",
            path: "Sources/RelayShelfCore"
        ),
        .executableTarget(
            name: "RelayShelf",
            dependencies: ["RelayShelfCore"],
            path: "Sources/RelayShelf"
        ),
        .testTarget(
            name: "RelayShelfCoreTests",
            dependencies: ["RelayShelfCore"],
            path: "Tests/RelayShelfCoreTests"
        )
    ]
)

