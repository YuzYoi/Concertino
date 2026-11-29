// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Concertino",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Concertino", targets: ["Concertino"])],
    targets: [
        .target(name: "ConcertinoCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "Concertino", dependencies: ["ConcertinoCore"], resources: [.copy("Marks"), .copy("Probe"), .process("Localization")]),
        .testTarget(name: "ConcertinoCoreTests", dependencies: ["ConcertinoCore"])
    ]
)
