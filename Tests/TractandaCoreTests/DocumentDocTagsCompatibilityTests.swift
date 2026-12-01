import TractandaClient
import XCTest

@testable import TractandaCore

final class DocumentDocTagsCompatibilityTests: XCTestCase {
    func testStandaloneContextualEligibilityLeavesFloorUnchangedUntilFirstPlacement() throws {
        try AttachmentFixtureCapacity.requireFree()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "document-contextual-standalone-" + Identifier.make())
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ItemStore.initializeFresh(root: root)
        let docs = DocumentContentStore(
            root: root, ownerUID: getuid(), minimumFreeBytes: AttachmentFixtureCapacity.reserveBytes,
            canonicalFormatSupport: store.canonicalFormats, personalFeatureGuard: true)
        let before = try XCTUnwrap(CanonicalReaderRequirement.load(root: root, ownerUID: getuid()))
        XCTAssertTrue(try docs.permitsContextualPages())
        XCTAssertEqual(try CanonicalReaderRequirement.load(root: root, ownerUID: getuid()), before)

        let id = try UUID.makeVersion1().uuidString.lowercased()
        let source = try AttachmentDocumentSource(
            itemID: id, revisionID: id, attachmentID: id,
            sha256: String(repeating: "a", count: 64), byteCount: 10, mediaType: "application/pdf")
        let geometry = try DocumentPageGeometry(
            sourceWidth: 512, sourceHeight: 256, sourceUnit: "pdfPoint",
            displayWidth: 512, displayHeight: 256, canvasWidth: 2048, canvasHeight: 1024,
            contentLeft: 0, contentTop: 0, contentWidth: 2048, contentHeight: 1024)
        let page = try AttachmentDocumentPage(
            pageNumber: 1, geometry: geometry, rasterSHA256: String(repeating: "b", count: 64),
            parsed: DoclingDocTagsParser.parse("<doctag><text>context budget</text></doctag>"),
            generatedTokens: DocumentGenerationLimits.legacyLimit, stopReason: "stop")
        let writer = try docs.begin(source: source, identity: .init())
        try writer.append(DocumentStoredPage(pageNumber: 1, sourceSHA256: source.sha256, page: page))
        let reference = try writer.publish()
        let feature = PersonalFeatureState.contextualPages
        let after = try XCTUnwrap(CanonicalReaderRequirement.load(root: root, ownerUID: getuid()))
        XCTAssertTrue(after.capabilities.contains(feature.id))
        XCTAssertFalse(after.capabilities.contains(feature.readerFence))
        XCTAssertEqual(try store.personalFeatureStatus().enabled, [feature.id])
        try docs.rebuildPlacement()
        XCTAssertEqual(try docs.readPage(reference, pageNumber: 1).page, page)
    }

    func testExtendedPageFencesOldReadersBeforePublication() throws {
        try AttachmentFixtureCapacity.requireFree()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "document-doctags-compatibility-" + Identifier.make())
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }

        let id = try UUID.makeVersion1().uuidString.lowercased()
        let source = try AttachmentDocumentSource(
            itemID: id, revisionID: id, attachmentID: id,
            sha256: String(repeating: "a", count: 64), byteCount: 10, mediaType: "application/pdf")
        let geometry = try DocumentPageGeometry(
            sourceWidth: 512, sourceHeight: 256, sourceUnit: "pdfPoint",
            displayWidth: 512, displayHeight: 256, canvasWidth: 2048, canvasHeight: 1024,
            contentLeft: 0, contentTop: 0, contentWidth: 2048, contentHeight: 1024)
        let documentStore = DocumentContentStore(
            root: root, ownerUID: getuid(), minimumFreeBytes: AttachmentFixtureCapacity.reserveBytes)
        func prepare(_ markup: String) throws -> (PreparedDocumentContent, DocumentStoredPage) {
            let output = try AttachmentDocumentPage(
                pageNumber: 1, geometry: geometry, rasterSHA256: String(repeating: "b", count: 64),
                parsed: DoclingDocTagsParser.parse(markup, profile: .codeBlocks),
                generatedTokens: 24, stopReason: "stop")
            let page = try DocumentStoredPage(pageNumber: 1, sourceSHA256: source.sha256, page: output)
            let writer = try documentStore.begin(source: source, identity: .init())
            try writer.append(page)
            return (try writer.preparePublication(), page)
        }

        let support = CanonicalFormatSupport.current
        let capability = CanonicalFormatSupport.extendedDocTags
        let oldReader = CanonicalFormatSupport(
            readerLevel: support.readerLevel, writerLevel: support.writerLevel,
            read: support.read, write: support.write,
            capabilities: support.capabilities.filter { $0 != capability },
            writeCapabilities: support.writeCapabilities.filter { $0 != capability })
        let (historical, oldPage) = try prepare("<doctag><text>historical</text></doctag>")
        let oldReference = try documentStore.publishPrepared(historical)
        try oldReader.require(XCTUnwrap(CanonicalReaderRequirement.load(root: root, ownerUID: getuid())))
        XCTAssertThrowsError(try oldReader.requireWriter(support))

        let (extended, newPage) = try prepare(
            "<doctag><code><loc_0><loc_0><loc_500><loc_500>\tlet x = 1\r\n</code></doctag>")
        XCTAssertThrowsError(
            try CanonicalReaderRequirement.beforeDocumentPlacementPublication(
                root: root, ownerUID: getuid(), requiredFeatures: [capability], support: oldReader)
        ) {
            XCTAssertEqual(($0 as? TractandaError)?.code, "incompatibleCanonicalReader")
        }
        try oldReader.require(XCTUnwrap(CanonicalReaderRequirement.load(root: root, ownerUID: getuid())))
        documentStore.beforeDirectoryPublicationForTesting = {
            let requirement = try XCTUnwrap(CanonicalReaderRequirement.load(root: root, ownerUID: getuid()))
            XCTAssertTrue(requirement.capabilities.contains(capability))
            XCTAssertThrowsError(try oldReader.require(requirement)) {
                XCTAssertEqual(($0 as? TractandaError)?.code, "incompatibleCanonicalReader")
            }
        }
        let newReference = try documentStore.publishPrepared(extended)
        XCTAssertEqual(try documentStore.readPage(newReference, pageNumber: 1), newPage)
        XCTAssertEqual(try documentStore.readPage(oldReference, pageNumber: 1), oldPage)
        XCTAssertEqual(try documentStore.manifest(newReference).identity, DocumentConverterIdentity())
        XCTAssertThrowsError(
            try AttachmentDocumentRepresentation(
                representationID: id, attachmentID: source.attachmentID, source: source,
                extractedAt: Timestamp.now(), identity: .init(), pages: [XCTUnwrap(newPage.page)]))
    }

    func testSavedPageMustMatchItsDerivedGrammarAndRawMarkup() throws {
        let raw = "<doctag><code>data</code></doctag>"
        let textBlock = try DoclingBlock(kind: .text, text: "data", textByteStart: 0, textByteEnd: 4)
        let codeBlock = try DoclingBlock(kind: .code, text: "data", textByteStart: 0, textByteEnd: 4)
        let location = try DoclingBoundingBox(left: 0, top: 0, right: 500, bottom: 500)
        let forgedBox = try DoclingBlock(
            kind: .code, location: location, text: "data", textByteStart: 0, textByteEnd: 4)
        for block in [textBlock, forgedBox] {
            let forged = try DoclingParsedPage(rawDocTags: raw, blocks: [block], text: "data")
            XCTAssertThrowsError(try forged.validateStoredDocTags())
        }
        try DoclingParsedPage(rawDocTags: raw, blocks: [codeBlock], text: "data").validateStoredDocTags()
        // Canonically equivalent Unicode can have different bytes of the same length.
        let literal = "a\u{0323}\u{0301}"
        let reordered = "a\u{0301}\u{0323}"
        XCTAssertEqual(literal, reordered)
        XCTAssertNotEqual(Data(literal.utf8), Data(reordered.utf8))
        let wrongText = try DoclingBlock(
            kind: .code, text: reordered, textByteStart: 0, textByteEnd: literal.utf8.count)
        XCTAssertThrowsError(
            try DoclingParsedPage(
                rawDocTags: "<doctag><code>\(literal)</code></doctag>", blocks: [wrongText], text: literal))
        let boxOnly = try DoclingDocTagsParser.parse(
            "<doctag><text><loc_0><loc_0><loc_500><loc_500>data</text></doctag>", profile: .codeBlocks)
        XCTAssertTrue(boxOnly.requiresExtendedDocTags)
        try boxOnly.validateStoredDocTags()
    }
}
