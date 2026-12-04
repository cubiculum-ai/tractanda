import Foundation
import TractandaCore
import XCTest

@testable import TractandaSetup

final class SetupPackageCompatibilityTests: XCTestCase {
    private let semanticProfile = "tractanda.peer-exchange.v2"
    private let storeID = "00000000-0000-1000-8000-000000000001"
    private static let installed = CanonicalFormatSupport.current
    static var poc25Support: CanonicalFormatSupport {
        let later = [
            CanonicalFormatSupport.searchableBlocks, CanonicalFormatSupport.searchableBlocksReaderFence,
            CanonicalFormatSupport.docLang, CanonicalFormatSupport.docLangReaderFence,
        ]
        return CanonicalFormatSupport(
            readerLevel: installed.readerLevel, writerLevel: installed.writerLevel,
            read: installed.read, write: installed.write,
            capabilities: installed.capabilities.filter { !later.contains($0) },
            writeCapabilities: installed.writeCapabilities.filter { !later.contains($0) })
    }

    private static let initial = CanonicalFormatSupport(
        readerLevel: installed.readerLevel, writerLevel: installed.writerLevel,
        read: installed.read, write: installed.write, capabilities: installed.capabilities,
        writeCapabilities: installed.writeCapabilities.filter {
            $0 != CanonicalFormatSupport.extendedDocTags && $0 != CanonicalFormatSupport.contextualPages
                && $0 != CanonicalFormatSupport.searchableBlocks && $0 != CanonicalFormatSupport.docLang
        }
    )

    private func declaration(
        support: CanonicalFormatSupport = SetupPackageCompatibilityTests.initial,
        semanticProfile: String = "tractanda.peer-exchange.v2",
        upgrade: SetupPackageCompatibility.Upgrade = .compatible,
        embedding: EmbeddingPayload? = .granite,
        document: DocumentExtractionPayload? = .pinned,
        version: String = "0.1.0-poc.23-test",
        arch: String = "x86_64",
        digest: String = String(repeating: "a", count: 64)
    ) -> SetupPackageCompatibility {
        SetupPackageCompatibility(
            manifestSHA256: digest, version: version, arch: arch,
            canonicalFormats: support, semanticProfile: semanticProfile, upgrade: upgrade,
            embedding: embedding, documentExtraction: document)
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func encodedObject(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    func testCurrentDeclarationRoundTripsBoundedAndPreservesFullModelRecipes() throws {
        let value = declaration()
        let encoded = try value.encoded()
        XCTAssertLessThanOrEqual(encoded.count, SetupPackageCompatibility.maximumBytes)
        let decoded = try SetupPackageCompatibility.decode(encoded)
        XCTAssertEqual(decoded, value)
        XCTAssertEqual(decoded.profile, SetupPackageCompatibility.profileName)
        XCTAssertEqual(decoded.semanticProfile, semanticProfile)
        XCTAssertEqual(decoded.canonicalFormats, Self.initial)
        XCTAssertEqual(decoded.embedding, .granite)
        XCTAssertEqual(decoded.documentExtraction, .legacyPinned)
        let document = try XCTUnwrap(try jsonObject(encoded)["documentExtraction"] as? [String: Any])
        XCTAssertNil(document["workerPoolProtocol"])
        var unsupported = try jsonObject(encoded)
        var altered = document
        altered["workerPoolProtocol"] = "tractanda.native-document-pool.v1"
        unsupported["documentExtraction"] = altered
        XCTAssertThrowsError(try SetupPackageCompatibility.decode(encodedObject(unsupported)))
        XCTAssertThrowsError(try SetupPackageCompatibility.decode(Data()))
        XCTAssertThrowsError(
            try SetupPackageCompatibility.decode(
                Data(repeating: 0x20, count: SetupPackageCompatibility.maximumBytes + 1)))
    }

    func testDecodeRejectsUnknownMissingDuplicateAndWrongTypedFields() throws {
        let encoded = try declaration().encoded()

        var unknown = try jsonObject(encoded)
        unknown["unreviewed"] = true
        XCTAssertThrowsError(try SetupPackageCompatibility.decode(encodedObject(unknown)))

        var missing = try jsonObject(encoded)
        missing.removeValue(forKey: "canonicalFormats")
        XCTAssertThrowsError(try SetupPackageCompatibility.decode(encodedObject(missing)))

        var wrongType = try jsonObject(encoded)
        wrongType["arch"] = 42
        XCTAssertThrowsError(try SetupPackageCompatibility.decode(encodedObject(wrongType)))

        var wrongSupportType = try jsonObject(encoded)
        var support = try XCTUnwrap(wrongSupportType["canonicalFormats"] as? [String: Any])
        support["readerLevel"] = "14"
        wrongSupportType["canonicalFormats"] = support
        XCTAssertThrowsError(try SetupPackageCompatibility.decode(encodedObject(wrongSupportType)))

        let text = String(decoding: encoded, as: UTF8.self)
        let duplicate = text.replacingOccurrences(
            of: "\"profile\":\"tractanda.linux-package.v1\"",
            with: "\"profile\":\"tractanda.linux-package.v1\",\"profile\":\"tractanda.linux-package.v1\"",
            options: .literal)
        XCTAssertNotEqual(duplicate, text)
        XCTAssertThrowsError(try SetupPackageCompatibility.decode(Data(duplicate.utf8)))

        let baseEmbedding = try jsonObject(JSONEncoder().encode(EmbeddingPayload.granite))
        var largeEmbedding = baseEmbedding
        largeEmbedding["modelRevision"] = String(
            repeating: "r", count: SetupPackageCompatibility.maximumBytes + 1)
        let oversizedRecipe = try JSONDecoder().decode(
            EmbeddingPayload.self, from: encodedObject(largeEmbedding))
        XCTAssertThrowsError(try declaration(embedding: oversizedRecipe).encoded())
    }

    func testCompatiblePackagesNeedMutualReaderWriterAndMatchingFeatureRecipes() throws {
        let old = declaration()
        let incoming = declaration(version: "0.1.0-poc.23-test.1")
        XCTAssertEqual(old.semanticProfile, incoming.semanticProfile)
        XCTAssertEqual(old.embedding, .granite)
        XCTAssertEqual(old.documentExtraction, .legacyPinned)
        XCTAssertNoThrow(try incoming.requireRollingUpgrade(from: old))

        XCTAssertNoThrow(try CanonicalFormatSupport.current.requireWriter(.legacy))
        XCTAssertThrowsError(try CanonicalFormatSupport.legacy.requireWriter(.current))

        let legacyPackage = declaration(support: .legacy)
        XCTAssertThrowsError(try declaration().requireRollingUpgrade(from: legacyPackage))
        XCTAssertThrowsError(try legacyPackage.requireRollingUpgrade(from: declaration()))
    }

    func testBreakingUnknownSemanticAndChangedModelRecipesCannotRoll() throws {
        let old = declaration()
        let breaking = declaration(upgrade: .coordinatedMaintenance)
        XCTAssertThrowsError(try breaking.requireRollingUpgrade(from: old))

        let unknownProfile = declaration(semanticProfile: "tractanda.peer-exchange.v3")
        XCTAssertNoThrow(try unknownProfile.validate())
        XCTAssertThrowsError(try unknownProfile.requireRollingUpgrade(from: old))

        let oldEmbedding = try XCTUnwrap(old.embedding)
        let changedEmbedding = try JSONDecoder().decode(
            EmbeddingPayload.self,
            from: encodedObject(
                {
                    var value = try jsonObject(JSONEncoder().encode(oldEmbedding))
                    value["modelRevision"] = "changed-model-recipe"
                    return value
                }()))
        XCTAssertThrowsError(try declaration(embedding: changedEmbedding).requireRollingUpgrade(from: old))

        let oldDocument = try XCTUnwrap(old.documentExtraction)
        let changedDocument = try JSONDecoder().decode(
            DocumentExtractionPayload.self,
            from: encodedObject(
                {
                    var value = try jsonObject(JSONEncoder().encode(oldDocument))
                    value["runtimePatchSHA256"] = String(repeating: "b", count: 64)
                    return value
                }()))
        // Runtime patch hashes identify the producer; retained document interpretation is unchanged.
        XCTAssertNoThrow(try declaration(document: changedDocument).requireRollingUpgrade(from: old))

        let changedParser = try JSONDecoder().decode(
            DocumentExtractionPayload.self,
            from: encodedObject(
                {
                    var value = try jsonObject(JSONEncoder().encode(oldDocument))
                    var identity = try XCTUnwrap(value["identity"] as? [String: Any])
                    identity["parser"] = "unsupported-parser-v9"
                    value["identity"] = identity
                    return value
                }()))
        XCTAssertThrowsError(try declaration(document: changedParser).requireRollingUpgrade(from: old))
        XCTAssertThrowsError(try declaration(document: nil).requireRollingUpgrade(from: old))
    }

    func testActualOldAndNewLinuxConverterProvenanceShareStoredSemanticContract() throws {
        let base = try XCTUnwrap(declaration().documentExtraction)
        func withConverter(_ digest: String) throws -> DocumentExtractionPayload {
            var value = try jsonObject(JSONEncoder().encode(base))
            var identity = try XCTUnwrap(value["identity"] as? [String: Any])
            identity["converter"] = "tractanda.docling-native.v2-idefics3-gelu-f32+linux-raster." + digest
            value["identity"] = identity
            return try JSONDecoder().decode(DocumentExtractionPayload.self, from: encodedObject(value))
        }
        let old = try withConverter("8edce98a4bc2d2c3e359f79010d17c67ee08f84409ef83149f3522b0629d3cae")
        let new = try withConverter("610fdf77f4d8f037ec0d6510d50023e9e8d02f79a36236e044e446150ffca013")
        XCTAssertNoThrow(
            try declaration(document: new).requireRollingUpgrade(from: declaration(document: old)))
        // This does not authorize the old executable as the new package payload.
        let incoming = declaration(document: new)
        let mismatched = BundleManifest(
            version: incoming.version, platform: "linux", arch: incoming.arch,
            files: [], embedding: incoming.embedding, documentExtraction: old,
            canonicalFormats: Self.installed)
        XCTAssertThrowsError(try incoming.requirePayload(mismatched, digest: incoming.manifestSHA256))
    }

    func testPayloadCommitmentBindsDigestVersionArchitectureAndAllBundledRecipes() throws {
        let value = declaration()
        let manifest = BundleManifest(
            version: value.version, platform: "linux", arch: value.arch, files: [],
            embedding: value.embedding, documentExtraction: value.documentExtraction,
            canonicalFormats: Self.installed)
        XCTAssertNoThrow(try value.requirePayload(manifest, digest: value.manifestSHA256))
        XCTAssertThrowsError(try value.requirePayload(manifest, digest: String(repeating: "b", count: 64)))

        let wrongVersion = BundleManifest(
            version: "0.1.0-poc.15", platform: "linux", arch: value.arch, files: [],
            embedding: value.embedding, documentExtraction: value.documentExtraction,
            canonicalFormats: Self.installed)
        XCTAssertThrowsError(try value.requirePayload(wrongVersion, digest: value.manifestSHA256))

        let wrongArch = BundleManifest(
            version: value.version, platform: "linux", arch: "arm64", files: [],
            embedding: value.embedding, documentExtraction: value.documentExtraction,
            canonicalFormats: Self.installed)
        XCTAssertThrowsError(try value.requirePayload(wrongArch, digest: value.manifestSHA256))

        let wrongFeatures = BundleManifest(
            version: value.version, platform: "linux", arch: value.arch, files: [],
            embedding: nil, documentExtraction: nil, canonicalFormats: Self.installed)
        XCTAssertThrowsError(try value.requirePayload(wrongFeatures, digest: value.manifestSHA256))

        let wrongSupport = BundleManifest(
            version: value.version, platform: "linux", arch: value.arch, files: [],
            embedding: value.embedding, documentExtraction: value.documentExtraction,
            canonicalFormats: .legacy)
        XCTAssertThrowsError(try value.requirePayload(wrongSupport, digest: value.manifestSHA256))
    }

    func testFullCurrentPayloadIsBoundWhileV1TransportRemainsLegacy() throws {
        let declaration = declaration()
        let current = BundleManifest(
            version: declaration.version, platform: "linux", arch: declaration.arch, files: [],
            embedding: declaration.embedding, documentExtraction: .pinned,
            canonicalFormats: Self.installed)
        XCTAssertNoThrow(try declaration.requirePayload(current, digest: declaration.manifestSHA256))
        XCTAssertThrowsError(
            try declaration.requirePayload(current, digest: String(repeating: "b", count: 64)))
        var payload = try jsonObject(JSONEncoder().encode(DocumentExtractionPayload.pinned))
        payload["workerPoolProtocol"] = "unsupported"
        let invalid = try JSONDecoder().decode(DocumentExtractionPayload.self, from: encodedObject(payload))
        let tampered = BundleManifest(
            version: declaration.version, platform: "linux", arch: declaration.arch, files: [],
            embedding: declaration.embedding, documentExtraction: invalid,
            canonicalFormats: Self.installed)
        XCTAssertThrowsError(try declaration.requirePayload(tampered, digest: declaration.manifestSHA256))
        payload["workerPoolProtocol"] = "tractanda.native-document-pool.v1"
        payload["workerProtocol"] = "unsupported"
        let wrongWorker = try JSONDecoder().decode(
            DocumentExtractionPayload.self, from: encodedObject(payload))
        let mismatch = BundleManifest(
            version: declaration.version, platform: "linux", arch: declaration.arch, files: [],
            embedding: declaration.embedding, documentExtraction: wrongWorker,
            canonicalFormats: Self.installed)
        XCTAssertThrowsError(try declaration.requirePayload(mismatch, digest: declaration.manifestSHA256))
    }

    func testOlderDebCannotOpenCurrentCanonicalRequirement() throws {
        let current = CanonicalFormatSupport.current
        let requirement = CanonicalReaderRequirement(
            storeID: storeID, minimumReaderLevel: current.writerLevel,
            recordFormats: current.write, capabilities: current.writeCapabilities)
        XCTAssertNoThrow(try current.require(requirement))

        let olderPackage = declaration(support: .legacy, version: "0.1.0-poc.14")
        XCTAssertThrowsError(try olderPackage.canonicalFormats.require(requirement))
        XCTAssertThrowsError(try olderPackage.requireRollingUpgrade(from: declaration()))
    }

    func testReaderFirstPackageRollsBeforeActivationWithoutRelaxingRetainedReaderFence() throws {
        let current = Self.poc25Support
        let contextual = CanonicalFormatSupport.contextualPages
        let contextualFence = CanonicalFormatSupport.contextualPagesReaderFence
        let full = CanonicalFormatSupport(
            readerLevel: current.readerLevel, writerLevel: current.writerLevel, read: current.read,
            write: current.write,
            capabilities: current.capabilities.filter {
                $0 != contextual && $0 != contextualFence
            }, writeCapabilities: current.writeCapabilities.filter { $0 != contextual })
        let initial = try SetupCanonicalPublishing.initialPackageSupport(full, version: "0.1.0-poc.24")
        let feature = CanonicalFormatSupport.extendedDocTags
        let fence = SetupCanonicalPublishing.readerFence
        let predecessor = CanonicalFormatSupport(
            readerLevel: full.readerLevel, writerLevel: full.writerLevel, read: full.read, write: full.write,
            capabilities: full.capabilities.filter { $0 != feature && $0 != fence },
            writeCapabilities: initial.writeCapabilities)
        let old = declaration(support: predecessor, version: SetupDocTagsPackageTransition.source)
        let development = declaration(support: initial)
        XCTAssertFalse(initial.writeCapabilities.contains(feature))
        XCTAssertTrue(initial.capabilities.contains(feature))
        XCTAssertTrue(full.writeCapabilities.contains(feature))
        XCTAssertNoThrow(try development.requireRollingUpgrade(from: old))
        XCTAssertNoThrow(try old.requireRollingUpgrade(from: development))
        XCTAssertThrowsError(try predecessor.requireWriter(full))

        let before = CanonicalReaderRequirement(
            storeID: storeID, minimumReaderLevel: full.readerLevel,
            recordFormats: full.write, capabilities: predecessor.capabilities)
        let after = CanonicalReaderRequirement(
            storeID: storeID, minimumReaderLevel: full.readerLevel,
            recordFormats: full.write, capabilities: full.capabilities)
        XCTAssertNoThrow(try old.canonicalFormats.require(before))
        XCTAssertThrowsError(try old.canonicalFormats.require(after))
        XCTAssertNoThrow(try development.canonicalFormats.require(after))

        let frozen = CanonicalFormatSupport(
            readerLevel: full.readerLevel, writerLevel: full.writerLevel, read: full.read, write: full.write,
            capabilities: full.capabilities.filter { $0 != fence }, writeCapabilities: full.writeCapabilities)
        let coordinated = declaration(
            support: frozen, upgrade: .coordinatedMaintenance, version: SetupDocTagsPackageTransition.target,
            digest: String(repeating: "b", count: 64))
        XCTAssertEqual(
            try SetupCanonicalPublishing.initialPackageSupport(frozen, version: coordinated.version), frozen)
        XCTAssertThrowsError(try coordinated.requireRollingUpgrade(from: old))
        XCTAssertNoThrow(try SetupDocTagsPackageTransition.requireTransition(coordinated, original: old))
        XCTAssertThrowsError(try coordinated.canonicalFormats.require(after))
        XCTAssertThrowsError(
            try SetupCanonicalPublishing.initialPackageSupport(full, version: coordinated.version))
    }

    func testPoc25PackageProjectsContextualWritesAndKeepsPoc24DocTagsReadable() throws {
        let full = Self.poc25Support
        let contextual = CanonicalFormatSupport.contextualPages
        let fence = CanonicalFormatSupport.contextualPagesReaderFence
        let retained = [CanonicalFormatSupport.extendedDocTags, SetupCanonicalPublishing.readerFence].sorted()
        let predecessorSupport = CanonicalFormatSupport(
            readerLevel: full.readerLevel, writerLevel: full.writerLevel, read: full.read, write: full.write,
            capabilities: full.capabilities.filter { $0 != contextual && $0 != fence },
            writeCapabilities: Self.initial.writeCapabilities)
        let predecessor = declaration(support: predecessorSupport, version: "0.1.0-poc.24")
        let newer = declaration(
            support: CanonicalFormatSupport(
                readerLevel: full.readerLevel, writerLevel: full.writerLevel, read: full.read,
                write: full.write,
                capabilities: full.capabilities, writeCapabilities: Self.initial.writeCapabilities),
            version: "0.1.0-poc.25")
        XCTAssertEqual(
            try SetupCanonicalPublishing.initialPackageSupport(full, version: "0.1.0-poc.25"),
            newer.canonicalFormats)
        XCTAssertEqual(try SetupPackageCompatibility.decode(newer.encoded()), newer)
        try newer.requireRollingUpgrade(from: predecessor)
        try predecessor.requireRollingUpgrade(from: newer)
        let before = CanonicalReaderRequirement(
            storeID: storeID, minimumReaderLevel: full.readerLevel, recordFormats: full.write,
            capabilities: retained)
        try predecessorSupport.require(before)
        try newer.canonicalFormats.require(before)
        let after = CanonicalReaderRequirement(
            storeID: storeID, minimumReaderLevel: full.readerLevel, recordFormats: full.write,
            capabilities: (retained + [contextual, fence]).sorted())
        XCTAssertThrowsError(try predecessorSupport.require(after))
        try newer.canonicalFormats.require(after)
    }
    func testSearchableBlocksWaitForReadersAndPreserveOlderInitialWrites() throws {
        let old = try SetupCanonicalPublishing.initialPackageSupport(
            Self.poc25Support, version: "0.1.0-poc.25")
        let current = try SetupCanonicalPublishing.initialPackageSupport(
            Self.installed, version: "development")
        XCTAssertEqual(old.writeCapabilities, current.writeCapabilities)
        let feature = CanonicalFormatSupport.searchableBlocks
        let fence = CanonicalFormatSupport.searchableBlocksReaderFence
        XCTAssertTrue(current.capabilities.contains(feature) && current.capabilities.contains(fence))
        let required = CanonicalReaderRequirement(
            storeID: storeID, minimumReaderLevel: current.readerLevel, recordFormats: current.write,
            capabilities: [feature, fence].sorted())
        XCTAssertThrowsError(try old.require(required))
        try current.require(required)
    }

    func testDocLangPackageAdvertisesReaderBeforeEnablingWrites() throws {
        let old = try SetupCanonicalPublishing.initialPackageSupport(
            Self.poc25Support, version: "0.1.0-poc.25")
        let current = try SetupCanonicalPublishing.initialPackageSupport(
            Self.installed, version: "development")
        XCTAssertEqual(old.writeCapabilities, current.writeCapabilities)
        let feature = CanonicalFormatSupport.docLang
        let fence = CanonicalFormatSupport.docLangReaderFence
        XCTAssertTrue(current.capabilities.contains(feature) && current.capabilities.contains(fence))
        XCTAssertFalse(current.writeCapabilities.contains(feature))
        let required = CanonicalReaderRequirement(
            storeID: storeID, minimumReaderLevel: current.readerLevel,
            recordFormats: current.read, capabilities: [feature, fence].sorted())
        XCTAssertThrowsError(try old.require(required))
        try current.require(required)
    }

}
