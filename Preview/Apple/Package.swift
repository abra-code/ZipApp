// swift-tools-version: 6.0
// The parts of the zip preview that work without Quick Look, so that they can be tested.

import PackageDescription

let package = Package(
    name: "ZipPreview",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ZipDirectory", targets: ["ZipDirectory"]),
    ],
    targets: [
        .target(name: "ZipDirectory"),
        .testTarget(name: "ZipDirectoryTests", dependencies: ["ZipDirectory"]),
    ]
)
