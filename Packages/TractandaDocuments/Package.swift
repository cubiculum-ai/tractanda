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

let docLangEnabled = Context.environment["TRACTANDA_DOCLING_V2"] == "1"
let docLangSettings: [SwiftSetting] = docLangEnabled ? [.define("TRACTANDA_DOCLING_V2")] : []

let package = Package(
    name: "TractandaDocuments",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DoclingRGB", targets: ["DoclingRGB"]),
        .library(name: "DoclingRaster", targets: ["DoclingRaster"]),
        .executable(name: "tractanda-document-converter", targets: ["TractandaDocumentConverter"]),
        .executable(name: "docling-raster-check", targets: ["DoclingRasterCheck"]),
        .executable(name: "docling-rgb-check", targets: ["DoclingRGBCheck"]),
    ],
    dependencies: [
        .package(path: "../TractandaClient"),
        runtimeDependency,
    ],
    targets: [
        .target(name: "DoclingRGB"),
        .target(
            name: "DoclingRaster",
            dependencies: ["DoclingRGB", .product(name: "TractandaClient", package: "TractandaClient")]),
        .executableTarget(name: "DoclingRasterCheck", dependencies: ["DoclingRaster", "DoclingRGB"]),
        .executableTarget(name: "DoclingRGBCheck", dependencies: ["DoclingRGB"]),
        .executableTarget(
            name: "TractandaDocumentConverter",
            dependencies: [
                "DoclingRGB", "DoclingRaster",
                .product(name: "TractandaClient", package: "TractandaClient"),
                .product(name: "MLXVLM", package: "vmlx-swift"),
                .product(name: "MLXLMCommon", package: "vmlx-swift"),
                .product(name: "MLXHuggingFace", package: "vmlx-swift"),
                .product(name: "VMLXTokenizers", package: "vmlx-swift"),
                .product(name: "MLXNN", package: "vmlx-swift"),
                .product(name: "MLX", package: "vmlx-swift"),
            ],
            resources: [
                .copy("Resources/ModelAssets.json"),
                .copy("Resources/DocLang500MAssets.json"), .copy("Resources/DocLang2BAssets.json"),
            ],
            swiftSettings: docLangSettings),
    ],
    swiftLanguageModes: [.v6]
)

#if os(Linux)
    // The reviewed build driver supplies a verified, target-specific native prefix.
    // These support libraries are bundled package inputs, never a host service.
    guard let native = Context.environment["TRACTANDA_DOCLING_NATIVE_PREFIX"],
        native.hasPrefix("/"), !native.contains("\0")
    else {
        fatalError("Linux Docling requires its verified private native build prefix")
    }
    package.dependencies.append(
        .package(
            url: "https://github.com/apple/swift-crypto.git",
            exact: "4.5.2"))
    package.targets.append(
        .target(
            name: "CDoclingRaster", path: "Sources/CDoclingRaster",
            exclude: [
                "raster.c", "png.c", "jpeg.c", "color.c", "metadata.c", "images.exports", "pdf.exports",
                "internal.h",
            ],
            sources: ["module.c"], publicHeadersPath: "include",
            cSettings: docLangEnabled ? [.define("TRACTANDA_DOCLING_V2")] : [],
            linkerSettings: [
                .unsafeFlags([
                    "-L" + native + "/lib", "-Xlinker", "-rpath", "-Xlinker",
                    "$ORIGIN/../lib/tractanda/document-native",
                ]),
                .linkedLibrary("tractanda_docling_pdf"),
            ] + (docLangEnabled ? [.linkedLibrary("tractanda_docling_images")] : [])))
    for target in package.targets where ["DoclingRaster", "TractandaDocumentConverter"].contains(target.name)
    {
        target.dependencies.append(.product(name: "Crypto", package: "swift-crypto"))
        if target.name == "DoclingRaster" { target.dependencies.append("CDoclingRaster") }
    }
    // This existing check generates Mac fixtures with CoreGraphics; the portable
    // regression target below supplies Linux checks without pulling Apple frameworks.
    package.products.removeAll { $0.name == "docling-raster-check" }
    package.targets.removeAll { $0.name == "DoclingRasterCheck" }
#endif
var rasterTestDependencies: [Target.Dependency] = [
    "DoclingRaster", "DoclingRGB", .product(name: "TractandaClient", package: "TractandaClient"),
]
#if os(Linux)
    rasterTestDependencies.append(.product(name: "Crypto", package: "swift-crypto"))
#endif
package.targets.append(
    .testTarget(
        name: "DoclingRasterTests",
        dependencies: rasterTestDependencies,
        resources: [.copy("Fixtures")], swiftSettings: docLangSettings))
package.targets.append(
    .testTarget(
        name: "DoclingConverterAssetTests",
        dependencies: ["TractandaDocumentConverter"]))
