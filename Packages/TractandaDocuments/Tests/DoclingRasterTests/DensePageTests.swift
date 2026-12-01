import DoclingRGB
import DoclingRaster
import Foundation
import TractandaClient
import XCTest

@MainActor
final class DensePageTests: XCTestCase {
    private func image(height: Int = 300, whiteRows: [Range<Int>]) throws -> PackedRGB8 {
        let width = 8
        var bytes = Data(repeating: 0, count: width * height * 3)
        for rows in whiteRows {
            bytes.replaceSubrange(
                rows.lowerBound * width * 3..<rows.upperBound * width * 3,
                with: Data(repeating: 255, count: rows.count * width * 3))
        }
        return try PackedRGB8(width: width, height: height, bytes: bytes)
    }

    private func complete(_ xml: String, tokens: Int) -> DoclingPageRegions.Attempt {
        .init(
            rawDocTags: "<doctag>\(xml)</doctag>", generatedTokens: tokens,
            stoppedNormally: true, lengthLimited: false)
    }

    func testRecoveryOverlapsWhitespacePreservesTableAndCodeAndRemapsCitations() async throws {
        let rgb = try image(whiteRows: [130..<170])
        let table = "<ched>Head<fcel>Valeur<nl><rhed>row<fcel>é"
        let prefix = "<doctag><otsl><loc_10><loc_25><loc_480><loc_160>\(table)</otsl>"
        var visited: [Range<Int>] = []
        let result = try await DoclingPageRegions.recover(rgb, wholePageRaw: prefix) { region in
            visited.append(region.rows)
            if region.rows.lowerBound == 0 {
                return complete("<otsl><loc_10><loc_40><loc_480><loc_300>\(table)</otsl>", tokens: 41)
            }
            return complete(
                "<code><loc_20><loc_120><loc_450><loc_380><_Swift_>i<10\r\n\tfin</code>", tokens: 32)
        }
        let recovered = try XCTUnwrap(result)
        XCTAssertEqual(visited, [0..<160, 140..<300])
        XCTAssertEqual(recovered.breaks, [150])
        XCTAssertEqual(recovered.generatedTokens, 73)
        XCTAssertEqual(
            recovered.rawDocTags,
            "<doctag><otsl><loc_10><loc_21><loc_480><loc_160>\(table)</otsl>"
                + "<code><loc_20><loc_297><loc_450><loc_436><_Swift_>i<10\r\n\tfin</code></doctag>")
        let page = try DoclingDocTagsParser.parse(recovered.rawDocTags)
        XCTAssertEqual(page.blocks.map(\.kind), [.table, .code])
        XCTAssertEqual(page.blocks[0].table?[1][1].text, "é")
        XCTAssertEqual(page.blocks[1].text, "i<10\r\n\tfin")
    }

    func testUnsafeSplitOrSuspectedTableContinuationReturnsNoPage() async throws {
        let rgb = try image(whiteRows: [130..<170])
        var visits = 0
        let crosses = """
            <doctag><otsl><loc_10><loc_180><loc_490><loc_300><fcel>unclosed
            """
        let unsafe = try await DoclingPageRegions.recover(rgb, wholePageRaw: crosses) { _ in
            visits += 1
            return complete("<text><loc_10><loc_40><loc_490><loc_300>text</text>", tokens: 20)
        }
        XCTAssertNil(unsafe)
        XCTAssertEqual(visits, 0)

        let prefix = "<doctag><title><loc_10><loc_10><loc_490><loc_30>title</title>"
        let edge = try await DoclingPageRegions.recover(rgb, wholePageRaw: prefix) { region in
            visits += 1
            return region.rows.lowerBound == 0
                ? complete("<otsl><loc_10><loc_350><loc_490><loc_450><fcel>edge</otsl>", tokens: 20)
                : complete("<text><loc_10><loc_200><loc_490><loc_300>next</text>", tokens: 20)
        }
        XCTAssertNil(edge)
        XCTAssertEqual(visits, 2)
    }

    func testOneLimitedBandRetriesAndProvenanceCountsOnlyAcceptedRegions() async throws {
        let rgb = try image(height: 600, whiteRows: [130..<170, 270..<330])
        let prefix = "<doctag><title><loc_10><loc_10><loc_490><loc_25>top</title>"
        var visited: [Range<Int>] = []
        let result = try await DoclingPageRegions.recover(rgb, wholePageRaw: prefix) { region in
            visited.append(region.ownership)
            if region.ownership == 0..<300 {
                return .init(
                    rawDocTags: "<doctag><text><loc_10><loc_40><loc_490><loc_80>partial",
                    generatedTokens: 7000,
                    stoppedNormally: false, lengthLimited: true)
            }
            return complete(
                "<text><loc_10><loc_150><loc_490><loc_280>\(region.ownership.lowerBound)</text>", tokens: 32)
        }
        let recovered = try XCTUnwrap(result)
        XCTAssertEqual(visited, [0..<300, 300..<600, 0..<150, 150..<300])
        XCTAssertEqual(recovered.breaks, [150, 300])
        XCTAssertEqual(recovered.generatedTokens, 96)
        XCTAssertEqual(try DoclingDocTagsParser.parse(recovered.rawDocTags).text, "0\n150\n300")
    }

    func testBothLimitedBandsRecoverFourContiguousRegions() async throws {
        let rgb = try image(height: 600, whiteRows: [130..<170, 270..<330, 430..<470])
        let prefix = "<doctag><title><loc_10><loc_10><loc_490><loc_25>top</title>"
        let result = try await DoclingPageRegions.recover(rgb, wholePageRaw: prefix) { region in
            if region.ownership.count == 300 {
                return .init(
                    rawDocTags: "<doctag><text><loc_10><loc_40><loc_490><loc_80>partial",
                    generatedTokens: 7000, stoppedNormally: false, lengthLimited: true)
            }
            return complete(
                "<text><loc_10><loc_150><loc_490><loc_280>\(region.ownership.lowerBound)</text>", tokens: 32)
        }
        let recovered = try XCTUnwrap(result)
        XCTAssertEqual(recovered.breaks, [150, 300, 450])
        XCTAssertEqual(recovered.generatedTokens, 128)
        XCTAssertEqual(try DoclingDocTagsParser.parse(recovered.rawDocTags).text, "0\n150\n300\n450")
    }

    func testRejectedRecoveryDoesNotDiscardPreviouslyObservedTables() async throws {
        let rgb = try image(whiteRows: [130..<170])
        let prefix = "<doctag><otsl><loc_10><loc_40><loc_480><loc_150><fcel>real</otsl>"
        let result = try await DoclingPageRegions.recover(rgb, wholePageRaw: prefix) { _ in
            complete("<text><loc_10><loc_120><loc_490><loc_300>replacement</text>", tokens: 30)
        }
        XCTAssertNil(result)
    }

    func testNoWhitespaceSeamDoesNotInventRegionalCoverage() async throws {
        let prefix = "<doctag><text><loc_10><loc_40><loc_480><loc_150>known</text>"
        let result = try await DoclingPageRegions.recover(image(whiteRows: []), wholePageRaw: prefix) { _ in
            XCTFail("No crop should be attempted without an ink-free seam")
            return complete("<text><loc_10><loc_120><loc_490><loc_300>unexpected</text>", tokens: 30)
        }
        XCTAssertNil(result)
    }

    func testOptionalContextualWorkerRequestRequiresLiteralTrue() throws {
        let id = "12345678-9abc-1def-8abc-0123456789ab"
        let identity = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(DocumentConverterIdentity()))
        let source: [String: Any] = [
            "itemID": id, "revisionID": id, "attachmentID": id, "sha256": String(repeating: "a", count: 64),
            "byteCount": 1, "mediaType": "image/png",
        ]
        let file: [String: Any] = [
            "device": 1, "inode": 1, "byteCount": 1, "mode": 0o100400, "uid": 1, "gid": 1,
            "modificationSeconds": 0, "modificationNanoseconds": 0,
        ]
        let binding = try NativeWorkerProtocol.binding(
            JSONSerialization.data(withJSONObject: [
                "protocol": NativeWorkerProtocol.name, "jobID": id, "sessionID": id,
                "source": source, "file": file, "identity": identity,
            ]))
        var object: [String: Any] = [
            "protocol": NativeWorkerProtocol.name, "jobID": id, "sessionID": id,
            "requestID": 1, "method": "convertPage", "pageNumber": 1,
        ]
        func decodeRequest() throws -> NativeWorkerRequest {
            try NativeWorkerProtocol.request(
                JSONSerialization.data(withJSONObject: object), binding: binding, previousID: 0, pageCount: 1)
        }
        let legacy = try decodeRequest()
        XCTAssertNil(legacy.contextualPage)
        object["contextualPage"] = true
        let contextual = try decodeRequest()
        XCTAssertEqual(contextual.contextualPage, true)
        for value in [false, 1, "true", NSNull()] as [Any] {
            object["contextualPage"] = value
            XCTAssertThrowsError(try decodeRequest())
        }
        object["contextualPage"] = true
        object["method"] = "close"
        object.removeValue(forKey: "pageNumber")
        XCTAssertThrowsError(try decodeRequest())

        var response = try NativeWorkerProtocol.boundObject(binding)
        response["type"] = "progress"
        response["requestID"] = 1
        response["pageNumber"] = 1
        response["phase"] = "generate"
        response["completed"] = 2000
        response["total"] = DocumentGenerationLimits.maximumProgressTokens
        let progress = try JSONSerialization.data(withJSONObject: response)
        try NativeWorkerProtocol.validateResponse(
            progress, binding: binding, outstanding: contextual, pageCount: 1)
        XCTAssertThrowsError(
            try NativeWorkerProtocol.validateResponse(
                progress, binding: binding, outstanding: legacy, pageCount: 1))

        let geometry = try DocumentPageGeometry(
            sourceWidth: 2048, sourceHeight: 1000, sourceUnit: "pixel", displayWidth: 2048,
            displayHeight: 1000,
            canvasHeight: 1000, contentLeft: 0, contentTop: 0, contentWidth: 2048, contentHeight: 1000)
        let candidate = DocumentGeneratedPage(
            pageNumber: 1, geometry: geometry, rasterSHA256: String(repeating: "b", count: 64),
            rawDocTags: "<doctag><text>first</text></doctag>", generatedTokens: 1100, stopReason: "stop",
            regionBreaks: [500])
        response = try NativeWorkerProtocol.boundObject(binding)
        response["type"] = "page"
        response["requestID"] = 1
        response["pageNumber"] = 1
        response["status"] = "converted"
        response["page"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(candidate))
        let pageResponse = try JSONSerialization.data(withJSONObject: response)
        try NativeWorkerProtocol.validateResponse(
            pageResponse, binding: binding, outstanding: contextual, pageCount: 1)
        XCTAssertThrowsError(
            try NativeWorkerProtocol.validateResponse(
                pageResponse, binding: binding, outstanding: legacy, pageCount: 1))
    }
}
