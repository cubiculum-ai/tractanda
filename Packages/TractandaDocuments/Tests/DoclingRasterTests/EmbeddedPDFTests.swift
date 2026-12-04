import Foundation
import TractandaClient
import XCTest

@testable import DoclingRaster

final class EmbeddedPDFTests: XCTestCase {
    private func pdf(_ pages: [(rotation: Int, commands: String)]) -> Data {
        func stream(_ content: String, dictionary: String = "") -> String {
            "<< /Length \(content.utf8.count) \(dictionary) >>\nstream\n\(content)\nendstream"
        }
        let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        let image = stream(
            "000000ffffff>",
            dictionary: "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceRGB "
                + "/BitsPerComponent 8 /Filter /ASCIIHexDecode")
        let mapping = stream(
            """
            /CIDInit /ProcSet findresource begin 12 dict begin begincmap
            /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
            /CMapName /Test def /CMapType 2 def
            1 begincodespacerange <00> <ff> endcodespacerange
            1 beginbfrange <41> <5a> <e000> endbfrange
            endcmap CMapName currentdict /CMap defineresource pop end end
            """)
        let badFont = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /ToUnicode 5 0 R >>"
        let ids = pages.indices.map { "\(7 + $0 * 2) 0 R" }.joined(separator: " ")
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count \(pages.count) /Kids [\(ids)] >>", font, image, mapping, badFont,
        ]
        for (index, page) in pages.enumerated() {
            objects.append(
                """
                << /Type /Page /Parent 2 0 R /MediaBox [0 0 220 180] /CropBox [12 8 210 170]
                /Rotate \(page.rotation) /Resources <<
                    /Font << /F1 3 0 R /F2 6 0 R >> /XObject << /Scan 4 0 R >>
                    /ExtGState << /Invisible << /ca 0 /CA 0 >> >>
                >> /Contents \(8 + index * 2) 0 R >>
                """)
            objects.append(stream(page.commands))
        }
        var result = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(result.count)
            result += Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = result.count
        result += Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets { result += Data(String(format: "%010d 00000 n \n", offset).utf8) }
        result += Data(
            "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return result
    }

    private let words = "BT /F1 12 Tf 25 140 Td (SELECTABLE PDF TEXT) Tj 0 -18 Td (SECOND LINE TEXT) Tj ET"
    private let scan = "q 198 0 0 162 12 8 cm /Scan Do Q"
    private let largeInset = "q 120 0 0 70 60 20 cm /Scan Do Q"
    private let logo = "q 18 0 0 18 12 8 cm /Scan Do Q"

    func testSelectableHeadingWithInlineScanRequiresOCR() throws {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "trial-inline", withExtension: "pdf", subdirectory: "Fixtures"))
        let file = try DoclingFileRasterSession.open(at: url, mediaType: "application/pdf", expected: nil)
        defer { file.close() }
        let selection = try file.inspectPDFText(pageNumber: 1)
        #if os(Linux)
            if case .unavailable = DoclingRasterizer.inspectPDFText(pdf([(0, words)]), pageNumber: 1) {
                throw XCTSkip("Installed PDF raster library predates the additive text ABI.")
            }
        #endif
        guard case .mixed = selection else {
            return XCTFail("The selectable heading covers only part of this page. Its inline scan needs OCR.")
        }
    }

    func testEmbeddedTextRequiresVisibleCoveragePerPage() throws {
        let input = pdf([
            (90, words), (0, scan), (0, largeInset + " " + words),
            (0, scan + " " + words.replacingOccurrences(of: "BT ", with: "BT 3 Tr ")),
            (0, "/Invisible gs " + words),
            (0, words.replacingOccurrences(of: "/F1", with: "/F2")),
            (0, ""), (0, "1 g " + words), (0, logo + " " + words),
        ])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-text-\(UUID()).pdf")
        try input.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try DoclingFileRasterSession.open(at: url, mediaType: "application/pdf", expected: nil)
        defer { file.close() }
        XCTAssertEqual(file.pageCount, 9)
        let first = try file.inspectPDFText(pageNumber: 1)
        #if os(Linux)
            if case .unavailable = first {
                throw XCTSkip("This retained PDFium raster library predates the additive text ABI.")
            }
        #endif
        guard case .candidate(let rotated) = first else { return XCTFail("No rotated text candidate") }
        let raster = try file.render(pageNumber: 1)
        let blocks = try XCTUnwrap(rotated.verifiedBlocks(in: raster))
        let expected = ["SELECTABLE PDF TEXT", "SECOND LINE TEXT"]
        XCTAssertEqual(blocks.map(\.text), expected)
        let firstLine = try XCTUnwrap(blocks.first { $0.text == expected[0] })
        let secondLine = try XCTUnwrap(blocks.first { $0.text == expected[1] })
        XCTAssertEqual(raster.geometry.sourceOriginX, 12)
        XCTAssertEqual(raster.geometry.sourceOriginY, 8)
        XCTAssertGreaterThan(firstLine.location.left, secondLine.location.left)
        XCTAssertLessThan(firstLine.location.top, firstLine.location.bottom)

        guard case .imageOnly = try file.inspectPDFText(pageNumber: 2) else {
            return XCTFail("Page 2 is a scan without a text layer")
        }
        guard case .mixed = try file.inspectPDFText(pageNumber: 3) else {
            return XCTFail("Page 3 has substantial raster content alongside selectable text")
        }
        for number in [4, 5] {
            guard case .invisible = try file.inspectPDFText(pageNumber: Int64(number)) else {
                return XCTFail("Page \(number) has an explicit nonpainting text layer")
            }
        }
        guard case .unmappable = try file.inspectPDFText(pageNumber: 6) else {
            return XCTFail("Private-use codepoints failed the mapping check")
        }
        guard case .empty = try file.inspectPDFText(pageNumber: 7) else {
            return XCTFail("Blank PDF unexpectedly offered text")
        }
        guard case .candidate(let white) = try file.inspectPDFText(pageNumber: 8) else {
            return XCTFail("Opaque white text requires a raster visibility check")
        }
        XCTAssertNil(white.verifiedBlocks(in: try file.render(pageNumber: 8)))
        guard case .candidate(let smallLogo) = try file.inspectPDFText(pageNumber: 9) else {
            return XCTFail("A small separate logo should not discard visible text")
        }
        XCTAssertEqual(
            smallLogo.verifiedBlocks(in: try file.render(pageNumber: 9))?.map(\.text), expected)
    }

    func testSelectableReaderUsesTheRetainedOriginalAfterPathReplacement() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-fd-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("original.pdf")
        try pdf([(0, words)]).write(to: path, options: .withoutOverwriting)
        let file = try DoclingFileRasterSession.open(at: path, mediaType: "application/pdf", expected: nil)
        defer { file.close() }
        try FileManager.default.moveItem(at: path, to: directory.appendingPathComponent("retained.pdf"))
        try pdf([(0, scan)]).write(to: path, options: .withoutOverwriting)

        let result = try file.inspectPDFText(pageNumber: 1)
        #if os(Linux)
            if case .unavailable = result {
                throw XCTSkip("This retained PDFium raster library predates the additive text ABI.")
            }
        #endif
        guard case .candidate(let original) = result else { return XCTFail("Text reader changed files") }
        let blocks = try XCTUnwrap(original.verifiedBlocks(in: file.render(pageNumber: 1)))
        XCTAssertEqual(blocks.map(\.text), ["SELECTABLE PDF TEXT", "SECOND LINE TEXT"])
    }

    private let twoColumns = [
        "BT /F1 7 Tf 25 139 Td (LEFT FIRST BLOCK) Tj ET",
        "BT /F1 7 Tf 128 139 Td (RIGHT FIRST BLOCK) Tj ET",
        "BT /F1 7 Tf 25 122 Td (LEFT SECOND BLOCK) Tj ET",
        "BT /F1 7 Tf 128 122 Td (RIGHT SECOND BLOCK) Tj ET",
    ].joined(separator: " ")

    func testSelectableColumnsReadInLogicalOrder() throws {
        let input = pdf([(90, "113 112 m 113 150 l S " + twoColumns)])
        let selection = DoclingRasterizer.inspectPDFText(input, pageNumber: 1)
        #if os(Linux)
            if case .unavailable = selection {
                throw XCTSkip("This retained PDFium raster library predates the additive text ABI.")
            }
        #endif
        guard case .candidate(let page) = selection else { return XCTFail("No simple-column candidate") }
        let raster = try XCTUnwrap(DoclingRasterizer.rasterize(input, mediaType: "application/pdf").first)
        let blocks = try XCTUnwrap(page.verifiedBlocks(in: raster))
        XCTAssertEqual(
            blocks.map(\.text),
            ["LEFT FIRST BLOCK", "LEFT SECOND BLOCK", "RIGHT FIRST BLOCK", "RIGHT SECOND BLOCK"])
    }

    func testRuledTableIsNotReadAsIndependentColumns() throws {
        let grid = "20 110 177 40 re 113 110 m 113 150 l 20 132 m 197 132 l S "
        let input = pdf([(90, grid + twoColumns)])
        let selection = DoclingRasterizer.inspectPDFText(input, pageNumber: 1)
        #if os(Linux)
            if case .unavailable = selection {
                throw XCTSkip("This retained PDFium raster library predates the additive text ABI.")
            }
        #endif
        guard case .mixed = selection else { return XCTFail("Ruled cells require OCR") }
    }

    func testRightToLeftColumnOrderingKeepsMappedTextAndRejectsAmbiguousLanes() {
        let crop = CGRect(x: 0, y: 0, width: 220, height: 180)
        func line(_ text: String, _ x: Int, _ y: Int) -> PDFSourceTextLine {
            PDFSourceTextLine(text: text, bounds: CGRect(x: x, y: y, width: 70, height: 10))
        }
        let right = [line("עמודה ימנית ראשונה", 120, 139), line("עמודה ימנית שנייה", 120, 122)]
        let left = [line("עמודה שמאלית ראשונה", 20, 139), line("עמודה שמאלית שנייה", 20, 122)]
        let raw = [left[0], right[0], left[1], right[1]]
        guard
            case .candidate(let columns) = PDFEmbeddedTextPage.select(
                lines: raw, crop: crop, rotation: 0)
        else { return XCTFail("No right-to-left column candidate") }
        XCTAssertEqual(columns.lines.map(\.text), (right + left).map(\.text))

        guard
            case .ambiguousLayout = PDFEmbeddedTextPage.select(
                lines: raw + [
                    PDFSourceTextLine(
                        text: "Spanning title", bounds: CGRect(x: 20, y: 155, width: 170, height: 10))
                ], crop: crop, rotation: 0)
        else { return XCTFail("A spanning block made the layout ambiguous") }
    }
}
