// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Tractanda",
    // Category preview uses Swift 6.4's checked Synchronization.Mutex.  The supported desktop
    // baseline is the current macOS 15 runtime; Linux remains supported by SwiftPM.
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TractandaCore", targets: ["TractandaCore"]),
        .library(name: "TractandaLearning", targets: ["TractandaLearning"]),
        .library(name: "TractandaVectors", targets: ["TractandaVectors"]),
        .executable(name: "tractanda", targets: ["TractandaCLI"]),
        .executable(name: "tractanda-mcp", targets: ["TractandaMCPCLI"]),
        .executable(name: "tractanda-tui", targets: ["TractandaTUICLI"]),
        .executable(name: "tractanda-auth-helper", targets: ["TractandaAuthHelper"]),
        .executable(name: "tractanda-setup", targets: ["TractandaSetup"]),
        .executable(name: "tractanda-layout17", targets: ["TractandaLayout17"]),
    ],
    dependencies: [
        .package(path: "Packages/TractandaClient"),
        .package(path: "Packages/TractandaPeerTLS"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.101.3"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1"),
        .package(url: "https://github.com/apple/swift-log.git", exact: "1.15.1"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2"),
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2"),
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
    ],
    targets: [
        .systemLibrary(
            name: "CSQLite", pkgConfig: "sqlite3",
            providers: [.apt(["libsqlite3-dev"]), .brew(["sqlite3"])]),
        .target(
            name: "CTractandaVec1",
            dependencies: ["CSQLite"],
            exclude: ["Vendor"],
            publicHeadersPath: "include"),
        .target(
            name: "TractandaVectors",
            dependencies: [
                "CSQLite", "CTractandaVec1",
                .product(name: "TractandaClient", package: "TractandaClient"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]),
        .target(
            name: "CTractandaPlatform",
            linkerSettings: [
                .linkedLibrary("pam"), .linkedLibrary("uuid", .when(platforms: [.linux])),
                .linkedLibrary("proc", .when(platforms: [.macOS])),
            ]),
        .executableTarget(name: "TractandaAuthHelper", dependencies: ["CTractandaPlatform"]),
        // Finite .17 installer tooling is deliberately absent from Core and the daemon.
        .target(
            name: "CTractandaLayout17", path: "Tools/Layout17Bridge", sources: ["moves.c"],
            publicHeadersPath: ".",
            cSettings: [
                .define("_DARWIN_C_SOURCE", .when(platforms: [.macOS])),
                .define("_GNU_SOURCE", .when(platforms: [.linux])),
            ]),
        .executableTarget(
            name: "TractandaLayout17",
            dependencies: [
                "CTractandaLayout17", "CSQLite", "TractandaCore",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "TractandaClient", package: "TractandaClient"),
            ], path: "Tools/Layout17Bridge",
            exclude: ["moves.c", "moves.h", "test_fixture.py", "test_moves.py"],
            sources: [
                "main.swift", "LegacyRecordCodec.swift", "PersonalRevisionMetadata.swift",
                "TransientDescriptorMap.swift",
            ]),
        .target(name: "CTractandaSetupMetadata", dependencies: ["CTractandaPlatform"]),
        .executableTarget(
            name: "TractandaSetup",
            dependencies: [
                "CTractandaPlatform", "CTractandaSetupMetadata", "TractandaCore",
                .product(name: "Crypto", package: "swift-crypto"),
            ], resources: [.copy("Resources/runtime-source-admissions.json")]),
        .target(name: "CTractandaTerminal"),
        .target(name: "TractandaLearning"),
        .target(
            name: "TractandaCore",
            dependencies: [
                "CSQLite", "CTractandaPlatform", "TractandaLearning", "TractandaVectors",
                .product(name: "TractandaClient", package: "TractandaClient"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]),
        .target(
            name: "TractandaPeerTransport",
            dependencies: [
                "TractandaCore", .product(name: "TractandaPeerTLS", package: "TractandaPeerTLS"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]),
        .testTarget(
            name: "TractandaPeerTransportTests",
            dependencies: [
                "TractandaPeerTransport", "TractandaCore",
                .product(name: "TractandaPeerTLS", package: "TractandaPeerTLS"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]),
        .target(name: "TractandaKanban", dependencies: ["TractandaCore"]),
        .target(
            name: "TractandaMCP",
            dependencies: [
                "TractandaCore", .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]),
        .executableTarget(name: "TractandaMCPCLI", dependencies: ["TractandaMCP", "TractandaCore"]),
        .target(
            name: "TractandaTUI",
            dependencies: [
                "TractandaCore", "CTractandaTerminal", "CTractandaPlatform",
                .product(name: "TractandaClient", package: "TractandaClient"),
            ],
            resources: [.process("Resources")]),
        .executableTarget(name: "TractandaTUICLI", dependencies: ["TractandaTUI", "TractandaCore"]),
        .target(
            name: "TractandaWeb",
            dependencies: [
                "TractandaCore", "TractandaKanban",
                .product(name: "TractandaClient", package: "TractandaClient"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ], resources: [.copy("Resources")]),
        .target(
            name: "TractandaServer",
            dependencies: [
                "TractandaCore", "TractandaWeb", "TractandaMCP", "TractandaKanban", "TractandaPeerTransport",
                "CTractandaPlatform",
                .product(name: "TractandaClient", package: "TractandaClient"),
                .product(name: "TractandaHTTPSIdentity", package: "TractandaPeerTLS"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]),
        .target(
            name: "TractandaMemory",
            dependencies: [
                "TractandaCore", "CTractandaPlatform",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "Markdown", package: "swift-markdown"),
            ]),
        .testTarget(name: "TractandaMemoryTests", dependencies: ["TractandaMemory", "TractandaCore"]),
        .executableTarget(
            name: "TractandaCLI",
            dependencies: [
                "TractandaCore", "TractandaKanban", "TractandaWeb", "TractandaServer", "CTractandaPlatform",
                "TractandaMemory",
            ]),
        .testTarget(name: "TractandaCLITests", dependencies: ["TractandaCLI", "TractandaCore"]),
        .testTarget(
            name: "TractandaCoreTests", dependencies: ["TractandaCore"], resources: [.copy("Fixtures")]),
        // Offline development support is compiled only into this opt-in test executable.
        .testTarget(
            name: "FirstSourceConversionTests", dependencies: ["TractandaCore"],
            path: "scripts/development/first-source-conversion", exclude: ["README.md", "run.py"]),
        .testTarget(name: "TractandaSetupTests", dependencies: ["TractandaSetup", "TractandaCLI"]),
        .testTarget(
            name: "TractandaLayout17Tests",
            dependencies: [
                "TractandaLayout17", "TractandaCore",
                .product(name: "TractandaClient", package: "TractandaClient"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]),
        .testTarget(
            name: "TractandaVectorsTests", dependencies: ["TractandaVectors", "CSQLite", "CTractandaVec1"]),
        .testTarget(name: "TractandaMCPTests", dependencies: ["TractandaMCP", "TractandaCore"]),
        .testTarget(name: "TractandaTUITests", dependencies: ["TractandaTUI", "TractandaCore"]),
        .testTarget(
            name: "TractandaLearningTests", dependencies: ["TractandaLearning"],
            resources: [.copy("Fixtures")]),
        .testTarget(
            name: "TractandaKanbanTests", dependencies: ["TractandaCore", "TractandaKanban", "TractandaWeb"]),
        .testTarget(
            name: "TractandaServerTests",
            dependencies: [
                "TractandaServer", "CTractandaPlatform", "TractandaPeerTransport",
                .product(name: "TractandaHTTPSIdentity", package: "TractandaPeerTLS"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
