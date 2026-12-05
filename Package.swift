// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Retroamp",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Retroamp", targets: ["Retroamp"])
    ],
    targets: [
        .executableTarget(name: "Retroamp"),
        .testTarget(name: "RetroampTests", dependencies: ["Retroamp"])
    ]
)
