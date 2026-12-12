// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-3.0-only
import PackageDescription

let package = Package(
    name: "ConcertinoCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ConcertinoCore", targets: ["ConcertinoCore"])],
    targets: [
        .target(name: "CTOML", exclude: ["LICENSE"]),
        .target(name: "ConcertinoCore", dependencies: ["CTOML"], linkerSettings: [.linkedLibrary("sqlite3")])
    ]
)
