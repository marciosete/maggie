// swift-tools-version: 5.9
import PackageDescription

// libghostty-vt, Ghostty's terminal engine, for Maggie Mobile. Build the xcframework
// first: `zig build -Demit-lib-vt -Demit-xcframework -Doptimize=ReleaseFast` (mobile/scripts/build.sh does).
let package = Package(
    name: "GhosttyVt",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "GhosttyVt", targets: ["GhosttyVt"]),
    ],
    targets: [
        .binaryTarget(name: "GhosttyVt", path: "../../zig-out/lib/ghostty-vt.xcframework"),
    ]
)
