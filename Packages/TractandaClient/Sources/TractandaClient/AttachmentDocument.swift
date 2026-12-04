import CoreFoundation
import Foundation

/// Operator-selected producer. Omitted profiles retain the original 258M producer.
public enum DocumentModelProfile: String, Codable, Equatable, CaseIterable, Sendable {
    case granite258M = "258m"
    case granite500mV2 = "v2-500m"
    case granite2bV2 = "v2-2b"

    public var isDocLang: Bool { self != .granite258M }

    public var modelRepository: String {
        switch self {
        case .granite258M: "ibm-granite/granite-docling-258M-mlx"
        case .granite500mV2: "ibm-granite/granite-docling-v2-500m-mlx"
        case .granite2bV2: "ibm-granite/granite-docling-v2-2b"
        }
    }

    public var modelRevision: String {
        switch self {
        case .granite258M: "a8b999991fe8c521a0cec749973414eaaf823731"
        case .granite500mV2: "e3039ddaed7428f7ce76cc17b6f55c116fd273fe"
        case .granite2bV2: "1a542535d21bf6cc423f9b0fa96e94641b65217a"
        }
    }

    public var artifactIdentifier: String {
        String(modelRepository.dropFirst("ibm-granite/".count)).lowercased()
    }

    public var maximumContext: Int {
        switch self {
        case .granite258M: 8192
        case .granite500mV2: 32768
        case .granite2bV2: 131072
        }
    }

    public var identityOnDocLangRuntime: DocumentConverterIdentity {
        DocumentConverterIdentity(
            profile: self, runtimeRevision: DocumentConverterIdentity.graniteV2RuntimeCodeSHA256)
    }

    public var identity: DocumentConverterIdentity {
        DocumentConverterIdentity(
            profile: self,
            runtimeRevision: isDocLang
                ? DocumentConverterIdentity.graniteV2RuntimeCodeSHA256
                : DocumentConverterIdentity.currentRuntimeCodeSHA256)
    }
}

public struct DocumentConverterIdentity: Codable, Equatable, Sendable {
    public let converter: String
    public let model: String
    public let modelRevision: String
    public let runtimeRevision: String
    public let preprocessing: String
    public let parser: String

    /// Finite reviewed source identity; changing shared source never broadens current execution.
    public static let currentRuntimeCodeSHA256 =
        "41b8b2b299d50909928dea01a7b6c1b06dde4f5131334fd7d1929c2e4ca5e136"

    /// Recursive compiler source digest at the V2 port, independent of the installed 258M package.
    public static let graniteV2RuntimeCodeSHA256 =
        "59aaa96c65aef345f30fbba2e36278f7e51baf8fbb48cb4e1fd7f71fd78f3c20"
    #if os(Linux)
        public static let graniteDocLangConverter = "tractanda.docling-native.v5-granite-doclang-linux-fp32"
    #else
        public static let graniteDocLangConverter = "tractanda.docling-native.v5-granite-doclang"
    #endif

    public static let sharedSourceConverter = "tractanda.docling-native.v3-shared-source"
    public static let linuxFP32Converter = "tractanda.docling-native.v4-linux-fp32"
    #if os(Linux)
        public static let currentConverterName = linuxFP32Converter
    #else
        public static let currentConverterName = sharedSourceConverter
    #endif

    public init() {
        self.init(profile: .granite258M, runtimeRevision: Self.currentRuntimeCodeSHA256)
    }

    public init(profile: DocumentModelProfile, runtimeRevision: String) {
        converter = profile.isDocLang ? Self.graniteDocLangConverter : Self.currentConverterName
        model = profile.modelRepository
        modelRevision = profile.modelRevision
        self.runtimeRevision = runtimeRevision
        preprocessing =
            profile.isDocLang ? Self.docLangPreprocessing : "opaque-rgb-content-crop-hf4561-pillow123-grid-v2"
        parser = profile.isDocLang ? Self.docLangParser : "doctags-strict-v1"
    }

    /// Actual selected helper source. This does not admit a runtime for installation.
    public init(runtimeRevision: String, converter: String) {
        self.converter = converter
        model = "ibm-granite/granite-docling-258M-mlx"
        modelRevision = "a8b999991fe8c521a0cec749973414eaaf823731"
        self.runtimeRevision = runtimeRevision
        preprocessing = "opaque-rgb-content-crop-hf4561-pillow123-grid-v2"
        parser = "doctags-strict-v1"
    }

    public static let docLangParser = "doclang-v1"
    public static let docLangPreprocessing = "upright-content-raster-doclang512-v1"

    /// Identifies an already produced DocLang representation. Execution admission is separate.
    public init(docLangConverter: String, model: String, modelRevision: String, runtimeRevision: String)
        throws
    {
        self.converter = docLangConverter
        self.model = model
        self.modelRevision = modelRevision
        self.runtimeRevision = runtimeRevision
        preprocessing = Self.docLangPreprocessing
        parser = Self.docLangParser
        try validate()
    }

    /// Finite registered native artifact profile; current source selection is separate.
    public static func approvedLinuxConverter(architecture: String) -> String? {
        approvedLinuxConverter(architecture: architecture, baseline: .debian13)
    }

    /// Package inspection selects the declared candidate baseline explicitly.
    public static func approvedLinuxConverter(
        architecture: String, baseline: LinuxBuildBaseline
    ) -> String? {
        LinuxDocumentConverterProfiles.converterName(
            digest: LinuxDocumentConverterProfiles.digest(architecture: architecture, baseline: baseline))
    }

    /// Exact finite native descriptor commitment, independent of semantic converter labels.
    public static func approvedLinuxDescriptorSHA256(
        architecture: String, baseline: LinuxBuildBaseline
    ) -> String? {
        LinuxDocumentConverterProfiles.digest(architecture: architecture, baseline: baseline)
    }

    /// Supported saved-page meaning, derived from existing wire fields. This is
    /// never encoded: changing a build fingerprint must not rewrite history.
    public func storedSemanticProfile() throws -> DocumentStoredSemanticProfile {
        guard Self.provenanceIdentifier(converter), Self.provenanceIdentifier(model),
            Self.provenanceRevision(modelRevision), Self.provenanceRevision(runtimeRevision)
        else { throw Self.unsupportedStoredIdentity() }
        switch (parser, preprocessing) {
        case ("doctags-strict-v1", "opaque-rgb-content-crop-hf4561-pillow123-grid-v2"): return .contentCropV2
        case ("doctags-strict-v1", "opaque-rgb2048-17tiles-v1"): return .legacyCanvasV1
        case (Self.docLangParser, Self.docLangPreprocessing): return .docLangPageV1
        default: throw Self.unsupportedStoredIdentity()
        }
    }

    /// Validate saved provenance and supported semantics; this grants no local
    /// execution authority and never selects an executable or model.
    public func validate() throws {
        _ = try storedSemanticProfile()
    }

    private static func provenanceIdentifier(_ value: String) -> Bool {
        let bytes = value.utf8
        func alphanumeric(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        return (1...256).contains(bytes.count) && bytes.first.map(alphanumeric) == true
            && bytes.allSatisfy { alphanumeric($0) || [43, 45, 46, 47, 58, 64, 95].contains($0) }
    }

    private static func provenanceRevision(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count)
            && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func unsupportedStoredIdentity() -> TractandaError {
        TractandaError(
            "unsupportedDocumentConverter", "Malformed provenance or unsupported stored document semantics.")
    }

    /// Saved provenance remains readable. New subprocess results must
    /// use the active profile; there is no legacy image-generation path.
    public var nativeModelProfile: DocumentModelProfile? {
        DocumentModelProfile.allCases.first { self == $0.identity || self == $0.identityOnDocLangRuntime }
    }

    public func generationProgressTotal(contextualPage: Bool) throws -> Int {
        guard let profile = nativeModelProfile else {
            throw TractandaError("unsupportedDocumentConverter", "Unrecognized native document producer.")
        }
        if profile.isDocLang { return profile.maximumContext }
        return contextualPage
            ? DocumentGenerationLimits.maximumProgressTokens : DoclingParsedPage.maximumRawBytes
    }

    public func validateCurrent() throws {
        guard nativeModelProfile != nil else {
            throw TractandaError(
                "unsupportedDocumentConverter", "Unsupported active document converter identity.")
        }
    }
}

public struct AttachmentDocumentSource: Codable, Equatable, Sendable {
    public let itemID: String
    public let revisionID: String
    public let attachmentID: String
    public let sha256: String
    public let byteCount: Int64
    public let mediaType: String

    public init(
        itemID: String, revisionID: String, attachmentID: String, sha256: String,
        byteCount: Int64, mediaType: String
    ) throws {
        self.itemID = itemID
        self.revisionID = revisionID
        self.attachmentID = attachmentID
        self.sha256 = sha256
        self.byteCount = byteCount
        self.mediaType = mediaType
        try validate()
    }

    public func validate() throws {
        for id in [itemID, revisionID, attachmentID] { try DocumentValue.validateID(id) }
        guard DocumentValue.isSHA256(sha256), byteCount > 0,
            ["image/png", "image/jpeg", "application/pdf"].contains(mediaType)
        else { throw TractandaError("unsupportedDocumentInput", "Unsupported document source or limit.") }
    }
}

/// Decoder bounds for the pinned Granite model and the four-region page contract.
/// The worker computes each actual output budget after preparing its image and prompt.
public enum DocumentGenerationLimits {
    public static let legacyLimit = 1024
    public static let maximumContext = 8192
    public static let maximumRegions = 4
    public static let maximumPageTokens = maximumRegions * maximumContext
    // A binary subdivision with four leaves visits up to seven nodes, including the full page.
    public static let maximumAttempts = 2 * maximumRegions - 1
    public static let maximumProgressTokens = maximumAttempts * maximumContext

    public static func validate(
        generatedTokens: Int, stopReason: String, regionBreaks: [Int]?, contentHeight: Double,
        contextualPage: Bool
    ) throws {
        if let regionBreaks {
            guard contextualPage, (1..<maximumRegions).contains(regionBreaks.count),
                regionBreaks.allSatisfy({ $0 > 0 && Double($0) < contentHeight }),
                zip(regionBreaks, regionBreaks.dropFirst()).allSatisfy(<)
            else { throw TractandaError("invalidDocumentOutput", "Invalid page region boundaries.") }
        }
        let limit = contextualPage ? (1 + (regionBreaks?.count ?? 0)) * maximumContext : legacyLimit
        guard stopReason == "stop", (0..<limit).contains(generatedTokens) else {
            throw TractandaError("truncatedDocumentOutput", "Document generation did not complete.")
        }
    }
}

/// A line read from the PDF's own character mapping, located on the upright page raster.
public struct DocumentPDFTextBlock: Codable, Equatable, Sendable {
    public let text: String
    public let location: DoclingBoundingBox

    public init(text: String, location: DoclingBoundingBox) {
        self.text = text
        self.location = location
    }

    public static func parse(_ lines: [Self]) throws -> DoclingParsedPage {
        guard (1...DoclingParsedPage.maximumBlocks).contains(lines.count) else {
            throw TractandaError("invalidDocumentOutput", "Invalid embedded PDF line count.")
        }
        var blocks: [DoclingBlock] = []
        var offset = 0
        for line in lines {
            try line.location.validate()
            guard line.location.left < line.location.right, line.location.top < line.location.bottom,
                !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !line.text.unicodeScalars.contains(where: {
                    ($0.value < 32 && $0.value != 9) || (127...159).contains($0.value)
                        || [0x2028, 0x2029, 0xFFFD].contains($0.value)
                }), line.text.utf8.count <= DoclingParsedPage.maximumTextBytes - offset
            else { throw TractandaError("invalidDocumentOutput", "Invalid embedded PDF line.") }
            let end = offset + line.text.utf8.count
            blocks.append(
                try DoclingBlock(
                    kind: .text, location: line.location, text: line.text, textByteStart: offset,
                    textByteEnd: end))
            offset = end + 1
        }
        return try DoclingParsedPage(
            rawDocTags: "", blocks: blocks, text: lines.map(\.text).joined(separator: "\n"))
    }
}

public enum DocumentPageTextSource: String, Codable, Equatable, Sendable {
    case pdfTextLayer
    case partialDocTags
    case docLang
    case partialDocLang

    public var isDocLang: Bool { self == .docLang || self == .partialDocLang }
    public var isPartial: Bool { self == .partialDocTags || self == .partialDocLang }
}

public struct AttachmentDocumentPage: Codable, Equatable, Sendable {
    public let pageNumber: Int
    public let geometry: DocumentPageGeometry
    public let rasterSHA256: String
    public let parsed: DoclingParsedPage
    public let generatedTokens: Int
    public let stopReason: String
    /// Interior horizontal seams, in content-raster pixels from the top of the original page.
    public let regionBreaks: [Int]?
    public let textSource: DocumentPageTextSource?

    public init(
        pageNumber: Int, geometry: DocumentPageGeometry, rasterSHA256: String,
        parsed: DoclingParsedPage, generatedTokens: Int, stopReason: String, regionBreaks: [Int]? = nil,
        textSource: DocumentPageTextSource? = nil
    ) throws {
        self.pageNumber = pageNumber
        self.geometry = geometry
        self.rasterSHA256 = rasterSHA256
        self.parsed = parsed
        self.generatedTokens = generatedTokens
        self.stopReason = stopReason
        self.regionBreaks = regionBreaks
        self.textSource = textSource
        try validate()
    }

    /// Materialize a completed, single-page V2 transcript against its actual upright input raster.
    public init(
        pageNumber: Int, geometry: DocumentPageGeometry, rasterSHA256: String, rawDocLang: String,
        generatedTokens: Int, stopReason: String
    ) throws {
        let projection = try DocLangParser.parse(rawDocLang)
        try self.init(
            pageNumber: pageNumber, geometry: geometry, rasterSHA256: rasterSHA256,
            parsed: projection.parsed, generatedTokens: generatedTokens, stopReason: stopReason,
            textSource: projection.isPartial ? .partialDocLang : .docLang)
    }

    public var requiresContextualPages: Bool {
        textSource?.isDocLang != true
            && (generatedTokens >= DocumentGenerationLimits.legacyLimit || regionBreaks != nil)
    }

    public func validate() throws {
        guard pageNumber > 0, DocumentValue.isSHA256(rasterSHA256) else {
            throw TractandaError("invalidDocumentOutput", "Invalid document page identity.")
        }
        guard (textSource?.isDocLang == true) == (parsed.rawDocLang != nil) else {
            throw TractandaError("invalidDocumentOutput", "Page source and transcript format disagree.")
        }
        if textSource == .pdfTextLayer {
            guard stopReason == "embeddedText", generatedTokens == 0, regionBreaks == nil,
                geometry.sourceUnit == "pdfPoint", parsed.rawDocTags.isEmpty
            else {
                throw TractandaError("invalidDocumentOutput", "Invalid embedded PDF text provenance.")
            }
            let lines = try parsed.blocks.map { block -> DocumentPDFTextBlock in
                guard block.kind == .text, let location = block.location else {
                    throw TractandaError("invalidDocumentOutput", "Invalid embedded PDF text block.")
                }
                return DocumentPDFTextBlock(text: block.text, location: location)
            }
            guard try DocumentPDFTextBlock.parse(lines) == parsed else {
                throw TractandaError("invalidDocumentOutput", "Embedded PDF text and ranges disagree.")
            }
        } else if let textSource, textSource.isDocLang {
            guard let raw = parsed.rawDocLang, stopReason == "stop", generatedTokens > 0, regionBreaks == nil
            else {
                throw TractandaError(
                    "invalidDocumentOutput", "DocLang requires a completed single-page generation.")
            }
            try geometry.validateContentCrop(requireMaximumEdge: false)
            let recovered = try DocLangParser.parse(raw)
            guard recovered.isPartial == textSource.isPartial, recovered.parsed == parsed,
                recovered.parsed.text.utf8.elementsEqual(parsed.text.utf8)
            else {
                throw TractandaError(
                    "invalidDocumentOutput", "Saved DocLang differs from its retained transcript.")
            }
        } else {
            try DocumentGenerationLimits.validate(
                generatedTokens: generatedTokens, stopReason: stopReason, regionBreaks: regionBreaks,
                contentHeight: geometry.contentHeight, contextualPage: true)
            if textSource == .partialDocTags {
                guard regionBreaks == nil else {
                    throw TractandaError(
                        "invalidDocumentOutput", "Partial OCR must retain its source transcript.")
                }
                let recovered = try DoclingDocTagsParser.parseReadableBlocks(parsed.rawDocTags)
                guard recovered == parsed, recovered.text.utf8.elementsEqual(parsed.text.utf8) else {
                    throw TractandaError(
                        "invalidDocumentOutput", "Partial OCR differs from its retained blocks.")
                }
            }
        }
        try geometry.validate()
        try parsed.validate()
    }
}

/// Bounded subprocess output. The store independently parses rawDocTags; a child
/// cannot supply trusted parsed blocks or canonical attachment identities.
public struct DocumentGeneratedPage: Codable, Equatable, Sendable {
    public let pageNumber: Int
    public let geometry: DocumentPageGeometry
    public let rasterSHA256: String
    public let rawDocTags: String
    public let generatedTokens: Int
    public let stopReason: String
    /// Interior horizontal seams, in content-raster pixels from the top of the original page.
    public let regionBreaks: [Int]?
    public let pdfTextBlocks: [DocumentPDFTextBlock]?
    public let partialBlocks: Bool?

    public init(
        pageNumber: Int, geometry: DocumentPageGeometry, rasterSHA256: String,
        rawDocTags: String, generatedTokens: Int, stopReason: String, regionBreaks: [Int]? = nil,
        pdfTextBlocks: [DocumentPDFTextBlock]? = nil, partialBlocks: Bool? = nil
    ) {
        self.pageNumber = pageNumber
        self.geometry = geometry
        self.rasterSHA256 = rasterSHA256
        self.rawDocTags = rawDocTags
        self.generatedTokens = generatedTokens
        self.stopReason = stopReason
        self.regionBreaks = regionBreaks
        self.pdfTextBlocks = pdfTextBlocks
        self.partialBlocks = partialBlocks
    }

    public func validateWorkerEvidence(
        status: String, mediaType: String, contextualPage: Bool, searchableBlocks: Bool
    ) throws {
        guard status == (partialBlocks == true ? "partial" : "converted"),
            partialBlocks != false, searchableBlocks || (pdfTextBlocks == nil && partialBlocks == nil)
        else { throw TractandaError("invalidDocumentOutput", "Unexpected page evidence for this request.") }
        if pdfTextBlocks != nil {
            guard mediaType == "application/pdf", partialBlocks == nil else {
                throw TractandaError("invalidDocumentOutput", "Embedded text requires a PDF original.")
            }
            _ = try materialize()
        } else {
            try DocumentGenerationLimits.validate(
                generatedTokens: generatedTokens, stopReason: stopReason, regionBreaks: regionBreaks,
                contentHeight: geometry.contentHeight, contextualPage: contextualPage)
            if partialBlocks == true { _ = try materialize() }
        }
    }

    /// Derive search text from the worker evidence. The worker cannot provide trusted ranges.
    public func materialize() throws -> AttachmentDocumentPage {
        let parsed: DoclingParsedPage
        let method: DocumentPageTextSource?
        if let pdfTextBlocks {
            guard rawDocTags.isEmpty, partialBlocks == nil else {
                throw TractandaError("invalidDocumentOutput", "Contradictory PDF and OCR evidence.")
            }
            parsed = try DocumentPDFTextBlock.parse(pdfTextBlocks)
            method = .pdfTextLayer
        } else if let partialBlocks {
            guard partialBlocks else {
                throw TractandaError("invalidDocumentOutput", "Invalid partial marker.")
            }
            parsed = try DoclingDocTagsParser.parseReadableBlocks(rawDocTags)
            method = .partialDocTags
        } else {
            parsed = try DoclingDocTagsParser.parse(rawDocTags)
            method = nil
        }
        return try AttachmentDocumentPage(
            pageNumber: pageNumber, geometry: geometry, rasterSHA256: rasterSHA256, parsed: parsed,
            generatedTokens: generatedTokens, stopReason: stopReason, regionBreaks: regionBreaks,
            textSource: method)
    }
}

public struct DocumentConversionResult: Codable, Equatable, Sendable {
    public let identity: DocumentConverterIdentity
    public let inputSHA256: String
    public let pages: [DocumentGeneratedPage]

    public init(identity: DocumentConverterIdentity, inputSHA256: String, pages: [DocumentGeneratedPage]) {
        self.identity = identity
        self.inputSHA256 = inputSHA256
        self.pages = pages
    }
}

/// A page selection from a complete saved extraction, not a canonical representation.
/// Selected pages may start at page two; totalPageCount describes the saved whole.
public struct AttachmentDocumentReadResult: Codable, Equatable, Sendable {
    public let itemID: String
    public let revisionID: String
    public let attachmentID: String
    public let representationID: String
    public let source: AttachmentDocumentSource
    public let extractedAt: String
    public let identity: DocumentConverterIdentity
    public let totalPageCount: Int64
    public let content: DocumentContentReference?
    public let outcomes: [DocumentStoredPage]?
    public let selectedPageNumber: Int?
    public let pages: [AttachmentDocumentPage]

    public init(
        revision: Revision, document: AttachmentDocumentRepresentation, pageNumber: Int?,
        savedPage: DocumentStoredPage? = nil
    ) throws {
        if let pageNumber,
            !(1...(document.content?.pageCount ?? Int64(document.pages.count))).contains(Int64(pageNumber))
        {
            throw TractandaError("notFound", "The saved document page is unavailable.")
        }
        itemID = revision.itemID
        revisionID = revision.revisionID
        attachmentID = document.attachmentID
        representationID = document.representationID
        source = document.source
        extractedAt = document.extractedAt
        identity = document.identity
        totalPageCount = document.content?.pageCount ?? Int64(document.pages.count)
        content = document.content
        outcomes = savedPage.map { [$0] }
        selectedPageNumber = pageNumber
        pages =
            savedPage.map { $0.page.map { [$0] } ?? [] }
            ?? (pageNumber.map { wanted in document.pages.filter { $0.pageNumber == wanted } }
                ?? document.pages)
    }
}

/// Original extraction provenance stays immutable; attachmentID is the current
/// local locator and is remapped independently when an item is copied.
public struct AttachmentDocumentRepresentation: Codable, Equatable, Sendable {
    public static let fieldName = "attachmentDocument"
    public static let maximumInputBytes: Int64 = 8 * 1024 * 1024
    public static let maximumAggregateEncodedBytes = 2 * 1024 * 1024
    public static let schemaName = "tractanda.attachment-document.v1"
    public static let storedSchemaName = "tractanda.attachment-document.v2"
    public let schema: String
    public let state: String
    public let representationID: String
    public let attachmentID: String
    public let source: AttachmentDocumentSource
    public let extractedAt: String
    public let identity: DocumentConverterIdentity
    public let pages: [AttachmentDocumentPage]
    public let content: DocumentContentReference?

    public init(
        representationID: String, attachmentID: String, source: AttachmentDocumentSource,
        extractedAt: String, identity: DocumentConverterIdentity, pages: [AttachmentDocumentPage]
    ) throws {
        schema = Self.schemaName
        state = "complete"
        self.representationID = representationID
        self.attachmentID = attachmentID
        self.source = source
        self.extractedAt = extractedAt
        self.identity = identity
        self.pages = pages
        content = nil
        try validate()
    }

    public init(
        representationID: String, attachmentID: String, source: AttachmentDocumentSource,
        extractedAt: String, identity: DocumentConverterIdentity, content: DocumentContentReference
    ) throws {
        schema = Self.storedSchemaName
        state = content.coverage.state
        self.representationID = representationID
        self.attachmentID = attachmentID
        self.source = source
        self.extractedAt = extractedAt
        self.identity = identity
        pages = []
        self.content = content
        try validate()
    }

    public func validate() throws {
        guard Timestamp.parse(extractedAt) != nil else {
            throw TractandaError("invalidDocumentOutput", "Invalid extraction date.")
        }
        if let content {
            try content.validate()
            guard schema == Self.storedSchemaName, state == content.coverage.state, pages.isEmpty,
                source.mediaType == "application/pdf" || content.pageCount == 1
            else {
                throw TractandaError("invalidDocumentOutput", "Invalid stored document representation.")
            }
        } else {
            guard schema == Self.schemaName, state == "complete",
                identity.parser != DocumentConverterIdentity.docLangParser, (1...2).contains(pages.count),
                pages.map(\.pageNumber) == Array(1...pages.count),
                !pages.contains(where: {
                    $0.parsed.requiresExtendedDocTags || $0.requiresContextualPages || $0.textSource != nil
                }),
                source.mediaType == "application/pdf" || pages.count == 1
            else {
                throw TractandaError("invalidDocumentOutput", "Invalid historical document representation.")
            }
        }
        try DocumentValue.validateID(representationID)
        try DocumentValue.validateID(attachmentID)
        try source.validate()
        try identity.validate()
        for page in pages {
            try page.validate()
            if identity.preprocessing == DocumentConverterIdentity().preprocessing {
                try page.geometry.validateContentCrop()
            } else {
                guard page.geometry.canvasWidth == 2048, page.geometry.canvasHeight == 2048 else {
                    throw TractandaError("invalidDocumentOutput", "Historical document canvas changed.")
                }
            }
        }
    }

    public func remapping(attachmentID: String, representationID: String) throws -> Self {
        if let content {
            return try Self(
                representationID: representationID, attachmentID: attachmentID, source: source,
                extractedAt: extractedAt, identity: identity, content: content)
        }
        return try Self(
            representationID: representationID, attachmentID: attachmentID, source: source,
            extractedAt: extractedAt, identity: identity, pages: pages)
    }

    public var itemValue: ItemValue {
        get throws {
            let object = try JSONSerialization.jsonObject(with: JSON.encode(self))
            guard case .object(var map) = try DocumentValue.tag(object) else {
                throw TractandaError("invalidDocumentOutput", "Invalid document representation encoding.")
            }
            map["extractedAt"] = .date(extractedAt)
            return .object(map)
        }
    }

    public init(_ value: ItemValue) throws {
        let object = try DocumentValue.untag(value)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        self = try DocumentValue.strictDecode(Self.self, data: data)
        try validate()
    }

    public static func representations(in fields: [String: ItemValue]) throws -> [Self] {
        guard let value = fields[fieldName] else { return [] }
        guard let values = value.array, values.count <= 128 else {
            throw TractandaError("resourceLimit", "Too many document representations.")
        }
        // Charge actual canonical tagged JSON, including indentation and raw output.
        guard try JSON.encode(value).count <= maximumAggregateEncodedBytes else {
            throw TractandaError("resourceLimit", "Document representations exceed their 2 MiB budget.")
        }
        let results = try values.map(Self.init)
        guard Set(results.map(\.representationID)).count == results.count,
            Set(results.map(\.attachmentID)).count == results.count
        else { throw TractandaError("invalidDocumentOutput", "Document representation IDs are duplicated.") }
        return results
    }
}

/// Strict JSON shape validation and the existing tagged canonical value encoding.
/// No serialized document structures are included as arbitrary prose in the corpus.
public enum DocumentValue {
    public static func strictDecode<T: Codable>(_ type: T.Type, data: Data) throws -> T {
        guard data.count <= AttachmentDocumentRepresentation.maximumAggregateEncodedBytes else {
            throw TractandaError("resourceLimit", "Document JSON exceeds its budget.")
        }
        let value = try JSON.decode(type, data)
        let original = try JSONSerialization.jsonObject(with: data)
        let canonical = try JSONSerialization.jsonObject(with: JSON.encode(value))
        guard let lhs = original as? NSDictionary, let rhs = canonical as? NSDictionary,
            lhs.isEqual(rhs)
        else { throw TractandaError("invalidDocumentOutput", "Document JSON has unknown or missing fields.") }
        return value
    }

    static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64
            && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validateID(_ value: String) throws {
        try Identifier.validate(value)
        guard let uuid = UUID(uuidString: value) else {
            throw TractandaError("invalidDocumentOutput", "Document identities must be UUIDv1.")
        }
        var raw = uuid.uuid
        let bytes = withUnsafeBytes(of: &raw) { Array($0) }
        guard bytes[6] >> 4 == 1, bytes[8] & 0xC0 == 0x80 else {
            throw TractandaError("invalidDocumentOutput", "Document identities must be UUIDv1.")
        }
    }

    fileprivate static func tag(_ value: Any, depth: Int = 0) throws -> ItemValue {
        guard depth < 16 else { throw TractandaError("resourceLimit", "Document structure is too deep.") }
        if let text = value as? String { return .text(text) }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .boolean(number.boolValue) }
            let double = number.doubleValue
            guard double.isFinite else { throw TractandaError("invalidDocumentOutput", "Nonfinite number.") }
            if String(cString: number.objCType) != "d" { return .integer(number.int64Value) }
            return .real(double)
        }
        if let array = value as? [Any] { return .list(try array.map { try tag($0, depth: depth + 1) }) }
        if let map = value as? [String: Any] {
            return .object(try map.mapValues { try tag($0, depth: depth + 1) })
        }
        throw TractandaError("invalidDocumentOutput", "Unsupported document value.")
    }

    fileprivate static func untag(_ value: ItemValue, depth: Int = 0) throws -> Any {
        guard depth < 16 else { throw TractandaError("resourceLimit", "Document structure is too deep.") }
        switch value {
        case .text(let text), .date(let text): return text
        case .integer(let number): return number
        case .real(let number): return number
        case .boolean(let flag): return flag
        case .list(let values): return try values.map { try untag($0, depth: depth + 1) }
        case .object(let map): return try map.mapValues { try untag($0, depth: depth + 1) }
        case .bytes, .reference:
            throw TractandaError("invalidDocumentOutput", "Unsupported tagged document value.")
        }
    }
}
