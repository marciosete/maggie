// swift-tools-version: 5.9
import PackageDescription

// A command-line Maggie Mobile, for checking the Mac's companion server end to end.
let package = Package(
    name: "remote-cli",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../MaggieRemote"),
    ],
    targets: [
        .executableTarget(
            name: "remote-cli",
            dependencies: [.product(name: "MaggieRemote", package: "MaggieRemote")]
        ),
    ]
)
