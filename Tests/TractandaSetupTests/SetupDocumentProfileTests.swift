import Foundation
import TractandaCore
import XCTest

@testable import TractandaSetup

final class SetupDocumentProfileTests: XCTestCase {
    private let digest = String(repeating: "1", count: 64)
    private let root = URL(fileURLWithPath: "/private/tmp/tractanda-setup-profile-fixture")

    private func payload(_ profile: DocumentModelProfile, platform: String = "linux") throws
        -> DocumentExtractionPayload
    {
        let converter = DocumentExtractionPayload.converterName(profile: profile, platform: platform)
        let runtime = DocumentConverterIdentity.graniteV2RuntimeCodeSHA256
        let identity =
            try profile.isDocLang
            ? DocumentConverterIdentity(
                docLangConverter: converter, model: profile.modelRepository,
                modelRevision: profile.modelRevision, runtimeRevision: runtime)
            : DocumentConverterIdentity(runtimeRevision: runtime, converter: converter)
        let assets = DocumentExtractionPayload.assetManifest(for: profile)
        return DocumentExtractionPayload(
            converterPath: DocumentExtractionPayload.converterPath(for: identity),
            identity: identity, workerProtocol: "tractanda.native-document-worker.v1",
            workerPoolProtocol: "tractanda.native-document-pool.v1",
            modelDirectory: "models/" + profile.artifactIdentifier,
            modelManifestPath: "licenses/Docling/" + assets.name,
            modelManifestSHA256: assets.sha256, runtimeRepository: "local-shared",
            runtimePatchManifestPath: nil, runtimePatchManifestSHA256: nil,
            runtimePatchIdentifier: nil, runtimePatchPath: nil, runtimePatchSHA256: nil,
            noticePaths: DocumentExtractionPayload.pinned.noticePaths,
            runtimeSource: RuntimeSourcePayload(
                schema: "tractanda.runtime-source-payload.v1",
                vmlxRevision: String(repeating: "1", count: 40),
                mlxRevision: String(repeating: "2", count: 40),
                runtimeCodeSHA256: runtime, executionSHA256: digest,
                sourceReceiptSHA256: digest, sourceManifestPath: "licenses/RuntimeSources/documents.json",
                sourceManifestSHA256: digest, qualificationSHA256: digest))
    }

    private func bundle(
        _ baseline: DocumentExtractionPayload?, alternates: [String: DocumentExtractionPayload]? = nil
    ) -> BundleManifest {
        BundleManifest(
            version: "0.1.0-poc.26", platform: "linux", arch: "arm64", files: [],
            documentExtraction: baseline, canonicalFormats: .current,
            modelProvisioningManifestPath: alternates == nil ? nil : "models/manifest.json",
            modelProvisioningManifestSHA256: alternates == nil ? nil : digest,
            documentProfiles: alternates)
    }

    func testFreshDefaultAndExplicitSelection() throws {
        let legacy = try payload(.granite258M)
        let small = try payload(.granite500mV2)
        let large = try payload(.granite2bV2)
        let multivariant = bundle(legacy, alternates: ["v2-500m": small, "v2-2b": large])
        XCTAssertEqual(try multivariant.selectedDocument(nil, preserving: nil), small)
        XCTAssertEqual(try multivariant.selectedDocument(.granite2bV2, preserving: nil), large)
        XCTAssertEqual(try multivariant.selectedDocument(.granite258M, preserving: nil), legacy)
        XCTAssertEqual(try bundle(legacy).selectedDocument(nil, preserving: nil), legacy)
        XCTAssertThrowsError(try bundle(legacy).selectedDocument(.granite500mV2, preserving: nil))
        XCTAssertNil(try bundle(nil).selectedDocument(nil, preserving: nil))
    }

    func testRetainsLegacyDisabledAndExplicitSelectionsThroughReceiptsAndRetries() throws {
        let legacy = try payload(.granite258M)
        let small = try payload(.granite500mV2)
        let large = try payload(.granite2bV2)
        let multivariant = bundle(legacy, alternates: ["v2-500m": small, "v2-2b": large])
        let roots = SetupRoots(platform: .linux, configuration: root)
        var receipt = try InstallationReceipt(
            options: SetupOptions(bundle: root), roots: roots, owner: "fixture", release: root,
            manifestSHA256: digest)
        XCTAssertEqual(try bundle(legacy).selectedDocument(nil, preserving: receipt, digest: digest), legacy)
        receipt.initialized = true
        receipt.state = .active
        XCTAssertNil(try multivariant.selectedDocument(nil, preserving: receipt, digest: digest))
        receipt.documentExtraction = .pinned
        XCTAssertEqual(try multivariant.selectedDocument(nil, preserving: receipt), legacy)
        XCTAssertEqual(try multivariant.selectedDocument(.granite2bV2, preserving: receipt), large)
        receipt.state = .preparing
        receipt.documentExtraction = large
        let reopened = try JSONDecoder().decode(InstallationReceipt.self, from: JSONEncoder().encode(receipt))
        XCTAssertEqual(try multivariant.selectedDocument(nil, preserving: reopened), large)
        XCTAssertThrowsError(try bundle(legacy).selectedDocument(nil, preserving: reopened))
        XCTAssertTrue(multivariant.containsDocumentSelection(reopened.documentExtraction))
        XCTAssertFalse(bundle(legacy).containsDocumentSelection(reopened.documentExtraction))
    }

    func testAlternateDescriptorRequiresSameExecutionAndStaysOutOfPreUnpackTransport() throws {
        let legacy = try payload(.granite258M)
        let small = try payload(.granite500mV2)
        let large = try payload(.granite2bV2)
        let multivariant = bundle(legacy, alternates: ["v2-500m": small, "v2-2b": large])
        XCTAssertNoThrow(try multivariant.validateDocumentProfiles(historical: true))
        XCTAssertThrowsError(
            try bundle(legacy, alternates: ["v2-500m": large, "v2-2b": small])
                .validateDocumentProfiles(historical: true))
        XCTAssertThrowsError(
            try bundle(legacy, alternates: ["v2-500m": small])
                .validateDocumentProfiles(historical: true))
        let mac = try payload(.granite500mV2, platform: "macos")
        XCTAssertNoThrow(try mac.validateSourceIdentity())
        XCTAssertEqual(mac.converterPath, "libexec/tractanda/documents/tractanda-document-converter")
        XCTAssertThrowsError(
            try bundle(legacy, alternates: ["v2-500m": mac, "v2-2b": large])
                .validateDocumentProfiles(historical: true))

        let compatibility = SetupPackageCompatibility(
            manifestSHA256: digest, version: multivariant.version, arch: multivariant.arch,
            canonicalFormats: try SetupCanonicalPublishing.initialPackageSupport(
                .current, version: multivariant.version),
            documentExtraction: multivariant.documentExtraction)
        let encoded = try compatibility.encoded()
        XCTAssertEqual(try SetupPackageCompatibility.decode(encoded), compatibility)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("documentProfiles"))
        XCTAssertNoThrow(try compatibility.requirePayload(multivariant, digest: digest))
        XCTAssertTrue(
            DocumentExtractionPayload.matchesCompatibilityBaseline(
                large, baseline: compatibility.documentExtraction))
        XCTAssertFalse(
            DocumentExtractionPayload.matchesCompatibilityBaseline(
                mac, baseline: compatibility.documentExtraction))
    }
}
