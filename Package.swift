// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Concertino",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Concertino", targets: ["Concertino"]),
        .library(name: "ConcertinoCore", targets: ["ConcertinoCore"])
    ],
    targets: [
        // tomlc17 R261116 (bfc5b9cd953daa07d095dc7e893954b2115ee8e0).
        .target(name: "CTOML", exclude: ["LICENSE"]),
        .target(name: "CZstd", exclude: ["LICENSE", "zstddeclib.inc"]),
        .target(name: "ConcertinoCore", dependencies: ["CTOML", "CZstd"],
                resources: [.copy("api-prices.json")],
                linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "Concertino", dependencies: ["ConcertinoCore"], resources: [
            .copy("Marks"), .copy("Probe"), .copy("KaTeX"), .copy("EnsembleApp"), .process("Localization")
        ]),
        .testTarget(name: "ConcertinoCoreTests", dependencies: ["ConcertinoCore"]),
        .testTarget(name: "ConcertinoAppTests", dependencies: ["Concertino", "ConcertinoCore"])
    ]
)
