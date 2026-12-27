// swift-tools-version: 6.0
// The parts of the zip preview that work without Quick Look, so that they can be tested. build.sh compiles their sources
// into the extension.

import PackageDescription

let package = Package(
    name: "ZipPreview",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ZipDirectory", targets: ["ZipDirectory"]),
        .library(name: "ZipListView", targets: ["ZipListView"]),
    ],
    targets: [
        .target(name: "ZipDirectory"),
        .target(name: "ZipListView", dependencies: ["ZipDirectory"]),
        .testTarget(name: "ZipDirectoryTests", dependencies: ["ZipDirectory"]),
        .testTarget(name: "ZipListViewTests", dependencies: ["ZipListView"]),
    ]
)
