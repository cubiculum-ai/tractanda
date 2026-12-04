import Foundation

/// Worker evidence only. Parsed blocks and their partial status are always derived locally.
public struct DocumentGeneratedDocLangPage: Codable, Equatable, Sendable {
    public let pageNumber: Int
    public let geometry: DocumentPageGeometry
    public let rasterSHA256: String
    public let generatedTokens: Int
    public let stopReason: String
    public let rawDocLang: String

    public init(
        pageNumber: Int, geometry: DocumentPageGeometry, rasterSHA256: String,
        generatedTokens: Int, stopReason: String, rawDocLang: String
    ) {
        self.pageNumber = pageNumber
        self.geometry = geometry
        self.rasterSHA256 = rasterSHA256
        self.generatedTokens = generatedTokens
        self.stopReason = stopReason
        self.rawDocLang = rawDocLang
    }

    public func materialize(identity: DocumentConverterIdentity, status: String) throws
        -> AttachmentDocumentPage
    {
        try identity.validate()
        guard identity.parser == DocumentConverterIdentity.docLangParser else {
            throw TractandaError("invalidDocumentOutput", "DocLang evidence requires a DocLang converter.")
        }
        let page = try AttachmentDocumentPage(
            pageNumber: pageNumber, geometry: geometry, rasterSHA256: rasterSHA256,
            rawDocLang: rawDocLang, generatedTokens: generatedTokens, stopReason: stopReason)
        guard status == (page.textSource?.isPartial == true ? "partial" : "converted") else {
            throw TractandaError("invalidDocumentOutput", "DocLang outcome disagrees with its transcript.")
        }
        return page
    }
}
