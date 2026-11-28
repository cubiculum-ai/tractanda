import Crypto
import Foundation
import XCTest

@testable import TractandaSetup

final class RuntimeSourcePayloadTests: XCTestCase {
    private var source: RuntimeSourcePayload {
        .init(
            schema: "tractanda.runtime-source-payload.v1", vmlxRevision: String(repeating: "a", count: 40),
            mlxRevision: String(repeating: "b", count: 40),
            runtimeCodeSHA256: String(repeating: "9", count: 64),
            executionSHA256: String(repeating: "c", count: 64),
            sourceReceiptSHA256: String(repeating: "d", count: 64),
            sourceManifestPath: "licenses/RuntimeSources/documents.json",
            sourceManifestSHA256: String(repeating: "e", count: 64),
            qualificationSHA256: String(repeating: "0", count: 64))
    }

    func testSourceReceiptCannotGrantItsOwnRuntimeAdmission() throws {
        let entry = BundleManifest.File(
            path: source.sourceManifestPath, sha256: source.sourceManifestSHA256,
            size: 123, mode: 0o644)
        try source.validate(files: [entry])
        XCTAssertThrowsError(
            try source.requireAdmission(component: "documents", platform: "macos", arch: "arm64"))
    }

    func testSourceManifestMustBePresentWithExactInventoryHash() {
        XCTAssertThrowsError(try source.validate(files: []))
        let changed = BundleManifest.File(
            path: source.sourceManifestPath, sha256: String(repeating: "f", count: 64),
            size: 123, mode: 0o644)
        XCTAssertThrowsError(try source.validate(files: [changed]))
    }

    func testPublicSourceProofUsesStableCodeAndRejectsChangedManifest() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let record: [String: Any] = [
            "schema": "tractanda.vmlx-public-source.v1", "revision": source.vmlxRevision,
            "tree": String(repeating: "b", count: 40), "captureReceiptSHA256": source.sourceReceiptSHA256,
            "runtimeCodeSHA256": source.runtimeCodeSHA256,
            "submodules": [["path": "Source/Cmlx/mlx", "revision": source.mlxRevision]],
            "behaviorSources": [
                [
                    "path": "Libraries/MLXVLM/Models/Idefics3.swift",
                    "sha256": String(repeating: "d", count: 64),
                ],
                [
                    "path": "Libraries/MLXLMCommon/SwitchLayers.swift",
                    "sha256": String(repeating: "d", count: 64),
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        let summary = RuntimeSourcePayload(
            schema: source.schema, vmlxRevision: source.vmlxRevision, mlxRevision: source.mlxRevision,
            runtimeCodeSHA256: source.runtimeCodeSHA256,
            executionSHA256: "14ac1552a72bb82f2cd5926cf47c3381d632a0771063b033ba1e15c7b00c3126",
            sourceReceiptSHA256: source.sourceReceiptSHA256, sourceManifestPath: source.sourceManifestPath,
            sourceManifestSHA256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            qualificationSHA256: source.qualificationSHA256)
        let path = folder.appendingPathComponent(summary.sourceManifestPath)
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: path)
        try summary.verifyManifest(at: folder)
        try Data("changed".utf8).write(to: path)
        XCTAssertThrowsError(try summary.verifyManifest(at: folder))
    }

    func testSourceAnnotationDoesNotChangeEmbeddingModelRecipe() {
        var annotated = EmbeddingPayload.granite
        annotated.runtimeSource = source
        XCTAssertNotEqual(annotated, .granite)
        XCTAssertTrue(EmbeddingPayload.sameModelRecipe(annotated, .granite))
        XCTAssertFalse(EmbeddingPayload.sameModelRecipe(annotated, .legacyQwen))
    }

    func testHistoricalDescriptorRoundTripRetainsPatchProvenance() throws {
        let data = try JSONEncoder().encode(DocumentExtractionPayload.pinned)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["runtimeSource"])
        XCTAssertNotNil(object["runtimePatchPath"])
        XCTAssertEqual(try JSONDecoder().decode(DocumentExtractionPayload.self, from: data), .pinned)
    }
}
