// swift-tools-version: 6.0
import PackageDescription

let libRawSwiftSettings: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I/opt/homebrew/opt/libraw/include"])]

let package = Package(
    name: "Veyo",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Veyo", targets: ["VeyoApp"]),
        .library(name: "RawCore", targets: ["RawCore"]),
        .library(name: "EditEngine", targets: ["EditEngine"]),
        .library(name: "VideoEngine", targets: ["VideoEngine"]),
        .library(name: "DevelopPanels", targets: ["DevelopPanels"]),
    ],
    targets: [
        .systemLibrary(name: "CLibRaw", path: "Sources/CLibRaw"),
        .target(
            name: "RawCore",
            dependencies: ["CLibRaw"],
            path: "Sources/RawCore",
            cSettings: [.unsafeFlags(["-I/opt/homebrew/opt/libraw/include"])],
            swiftSettings: libRawSwiftSettings,
            linkerSettings: [.unsafeFlags(["-L/opt/homebrew/opt/libraw/lib", "-lraw_r", "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/opt/libraw/lib"])]
        ),
        .target(name: "EditEngine", dependencies: ["RawCore"], path: "Sources/EditEngine", swiftSettings: libRawSwiftSettings),
        .target(name: "VideoEngine", dependencies: ["EditEngine"], path: "Sources/VideoEngine", swiftSettings: libRawSwiftSettings),
        .target(name: "DevelopPanels", dependencies: ["EditEngine", "RawCore"], path: "Sources/DevelopPanels", swiftSettings: libRawSwiftSettings),
        .executableTarget(name: "VeyoApp", dependencies: ["RawCore", "EditEngine", "VideoEngine", "DevelopPanels"], path: "Sources/VeyoApp", swiftSettings: libRawSwiftSettings),
        .testTarget(name: "RawCoreTests", dependencies: ["RawCore"], path: "Tests/RawCoreTests", swiftSettings: libRawSwiftSettings),
        .testTarget(name: "EditEngineTests", dependencies: ["EditEngine"], path: "Tests/EditEngineTests", swiftSettings: libRawSwiftSettings),
        .testTarget(name: "DevelopPanelsTests", dependencies: ["DevelopPanels"], path: "Tests/DevelopPanelsTests", swiftSettings: libRawSwiftSettings),
        .testTarget(name: "VideoEngineTests", dependencies: ["VideoEngine", "EditEngine"], path: "Tests/VideoEngineTests", swiftSettings: libRawSwiftSettings),
        .testTarget(name: "IntegrationTests", dependencies: ["RawCore", "EditEngine"], path: "Tests/IntegrationTests", swiftSettings: libRawSwiftSettings),
    ],
    swiftLanguageModes: [.v5]
)
