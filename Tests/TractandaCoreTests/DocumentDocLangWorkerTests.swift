import Foundation
import TractandaClient
import XCTest

@testable import TractandaCore

final class DocumentDocLangWorkerTests: XCTestCase {
    private func fixture() throws -> [String: Any] {
        let root = try XCTUnwrap(
            Bundle.module.url(
                forResource: "NativeDocumentWorker", withExtension: nil, subdirectory: "Fixtures"))
        let frame = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: root.appendingPathComponent("response-converted.json")))
                as? [String: Any])
        var page = try XCTUnwrap(frame["page"] as? [String: Any])
        page.removeValue(forKey: "rawDocTags")
        page["rawDocLang"] =
            #"<doclang><heading level="2"><location value="53"/><location value="43"/><location value="300"/><location value="72"/>Measurement Ledger</heading><table><location value="53"/><location value="91"/><location value="459"/><location value="298"/><ched/>Measured quantities<lcel/><lcel/><nl/><ched/>Code<ched/>Width<ched/>Height<nl/><fcel/>AX-4<fcel/>108 mm<fcel/>52 mm<nl/><fcel/>BK-7<fcel/>220 mm<fcel/>74 mm<nl/><fcel/>CN-3<fcel/>90 mm<fcel/>16 mm<nl/></table><text><location value="46"/><location value="320"/><location value="293"/><location value="335"/>Table 1. Laboratory stock sample.</text></doclang>"#
        return page
    }

    private func identity() throws -> DocumentConverterIdentity {
        try DocumentConverterIdentity(
            docLangConverter: "reference-granite-mlx", model: "ibm-granite/granite-docling-v2-2b",
            modelRevision: "1a542535d21bf6cc423f9b0fa96e94641b65217a",
            runtimeRevision: "96994fdaf104a3b4f2958dea6c90da4caedefc0ecf83f019687f52b83c53d36d")
    }

    func testExactEvidenceAndDerivedPartialStatus() throws {
        var page = try fixture()
        let identity = try identity()
        let decoded = try NativeWorkerProtocol.decodeDocLangPage(
            page, identity: identity, status: "converted", pageNumber: 1)
        XCTAssertTrue(decoded.parsed.text.contains("Measurement Ledger"))
        XCTAssertTrue(decoded.parsed.text.contains("AX-4"))
        XCTAssertEqual(decoded.textSource, .docLang)
        page["rawDocLang"] = "<doclang><unknown>excluded</unknown><text>visible</text></doclang>"
        let partial = try NativeWorkerProtocol.decodeDocLangPage(
            page, identity: identity, status: "partial", pageNumber: 1)
        XCTAssertEqual(partial.textSource, .partialDocLang)
        XCTAssertEqual(partial.parsed.text, "visible")
        XCTAssertThrowsError(
            try NativeWorkerProtocol.decodeDocLangPage(
                page, identity: identity, status: "converted", pageNumber: 1))
    }

    func testRejectsWrongIdentityShapeAndIncompleteGeneration() throws {
        let valid = try fixture()
        let identity = try identity()
        XCTAssertThrowsError(
            try NativeWorkerProtocol.decodeDocLangPage(
                valid, identity: DocumentConverterIdentity(), status: "converted", pageNumber: 1))
        XCTAssertThrowsError(
            try NativeWorkerProtocol.decodeDocLangPage(
                valid, identity: identity, status: "converted", pageNumber: 2))
        for (key, value) in [("rawDocTags", "<doctag/>"), ("blocks", "forged")] {
            var extra = valid
            extra[key] = value
            XCTAssertThrowsError(
                try NativeWorkerProtocol.decodeDocLangPage(
                    extra, identity: identity, status: "converted", pageNumber: 1))
        }
        var incomplete = valid
        incomplete["stopReason"] = "length"
        XCTAssertThrowsError(
            try NativeWorkerProtocol.decodeDocLangPage(
                incomplete, identity: identity, status: "converted", pageNumber: 1))
        XCTAssertThrowsError(try identity.validateCurrent())
    }
    func testV2ProgressUsesTheBoundModelContextAlsoWithoutLegacyRegionFeature() throws {
        let root = try XCTUnwrap(
            Bundle.module.url(
                forResource: "NativeDocumentWorker", withExtension: nil, subdirectory: "Fixtures"))
        let data = try Data(contentsOf: root.appendingPathComponent("binding.json"))
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for profile in [DocumentModelProfile.granite500mV2, .granite2bV2] {
            fields["identity"] = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(profile.identity))
            let binding = try NativeWorkerProtocol.binding(JSONSerialization.data(withJSONObject: fields))
            var request = NativeWorkerRequest(
                protocolName: NativeWorkerProtocol.name, jobID: binding.jobID, sessionID: binding.sessionID,
                requestID: 1, method: "convertPage", pageNumber: 1)
            var progress = fields.merging([
                "type": "progress", "requestID": 1, "pageNumber": 1, "phase": "generate", "completed": 1,
                "total": profile.maximumContext,
            ]) { _, new in new }
            for contextual in [false, true] {
                request.contextualPage = contextual ? true : nil
                try NativeWorkerProtocol.validateResponse(
                    JSONSerialization.data(withJSONObject: progress), binding: binding, outstanding: request,
                    pageCount: 1)
            }
            progress["total"] = profile.maximumContext + 1
            XCTAssertThrowsError(
                try NativeWorkerProtocol.validateResponse(
                    JSONSerialization.data(withJSONObject: progress), binding: binding, outstanding: request,
                    pageCount: 1))
        }
    }

}
