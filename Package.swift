// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PetBell",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PetBell", targets: ["PetBell"]),
        .executable(name: "PetBellRelay", targets: ["PetBellRelay"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: nil),
        .target(name: "PetBellCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "PetBell", dependencies: ["PetBellCore"]),
        .executableTarget(name: "PetBellRelay", dependencies: ["PetBellCore"]),
        .testTarget(name: "PetBellCoreTests", dependencies: ["PetBellCore", "CSQLite"]),
        .testTarget(name: "PetBellAppTests", dependencies: ["PetBell", "PetBellCore"]),
    ]
)
