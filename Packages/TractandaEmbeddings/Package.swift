// swift-tools-version: 6.4
import PackageDescription

// Source policy is shared by both optional helpers. Local builds are run by
// scripts/build-vmlx-helper.py, which holds the shared lock for the whole build.
let runtimeDependency: Package.Dependency = {
    switch Context.environment["TRACTANDA_VMLX_SOURCE"] ?? "local" {
    case "local":
        guard
            Context.environment["TRACTANDA_VMLX_LOCK_HELD"] == "1"
                || Context.environment["TRACTANDA_VMLX_SNAPSHOT"] == "1"
        else {
            fatalError("Local vmlx requires scripts/build-vmlx-helper.py under the shared lock")
        }
        guard let path = Context.environment["TRACTANDA_VMLX_PATH"], path.hasPrefix("/") else {
            fatalError("Local vmlx requires an injected absolute TRACTANDA_VMLX_PATH")
        }
        return .package(path: path)
    case "public":
        return .package(url: "https://github.com/cubiculum-ai/vmlx-swift.git", branch: "shared")
    case "upstream":
        return .package(url: "https://github.com/osaurus-ai/vmlx-swift.git", branch: "main")
    default:
        fatalError("Unknown TRACTANDA_VMLX_SOURCE; choose local, public or upstream explicitly")
    }
}()

let package = Package(
    name: "TractandaEmbeddings",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "ListenerRuntime"),
        runtimeDependency,
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.101.3"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2"),
    ],
    targets: [
        .executableTarget(
            name: "TractandaEmbeddingsHost",
            dependencies: [
                .product(name: "TractandaListenerRuntime", package: "ListenerRuntime"),
                .product(name: "MLX", package: "vmlx-swift"),
                .product(name: "MLXEmbedders", package: "vmlx-swift"),
                .product(name: "MLXLMCommon", package: "vmlx-swift"),
                .product(name: "VMLXTokenizers", package: "vmlx-swift"),
                .product(name: "MLXHuggingFace", package: "vmlx-swift"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)

#if os(Linux)
    // The pinned native SwiftPM driver treats main.swift as a script unless this
    // explicit @main executable target is parsed as a library. Model code is unchanged.
    for target in package.targets where target.name == "TractandaEmbeddingsHost" {
        target.swiftSettings?.append(.unsafeFlags(["-parse-as-library"]))
    }
#endif
