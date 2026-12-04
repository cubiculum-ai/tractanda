import XCTest

@testable import TractandaClient

final class DocLangTableTests: XCTestCase {
    func testMergedGridPreservesAnchorOnce() throws {
        let raw =
            "<doclang><table><ched/>All<lcel/><nl/><ucel/><xcel/><nl/><fcel/>A<fcel/>B<nl/></table></doclang>"
        let page = try DocLangParser.parse(raw)
        XCTAssertFalse(page.isPartial)
        let block = try XCTUnwrap(page.parsed.blocks.first)
        let cells = try XCTUnwrap(block.table)
        XCTAssertEqual(cells[0][0].rowSpan, 2)
        XCTAssertEqual(cells[0][0].columnSpan, 2)
        XCTAssertEqual(cells[0][1].kind, .empty)
        XCTAssertEqual(cells[1][0].kind, .empty)
        XCTAssertEqual(cells[1][1].kind, .empty)
        XCTAssertEqual(block.text, "All\t\n\t\nA\tB")
        try page.parsed.validate()
    }

    func testOracleHorizontalAndEmptyVertical() throws {
        let raw =
            "<doclang><table><ched/>Measured quantities<lcel/><lcel/><nl/><ched/>Code<ched/>Width<ched/>Height<nl/><fcel/>AX-4<fcel/>108 mm<fcel/>52 mm<nl/></table><table><ecel/><fcel/>Other<nl/><ucel/><fcel/>Data<nl/></table></doclang>"
        let page = try DocLangParser.parse(raw)
        XCTAssertFalse(page.isPartial)
        XCTAssertEqual(page.parsed.blocks[0].table?[0][0].columnSpan, 3)
        XCTAssertEqual(page.parsed.blocks[1].table?[0][0].rowSpan, 2)
        XCTAssertEqual(page.parsed.blocks[1].table?[0][0].kind, .empty)
    }

    func testAmbiguousAndRaggedArePartialAndSafe() throws {
        let ragged = try DocLangParser.parse(
            "<doclang><table><fcel/>A<fcel/>B<nl/><fcel/>C<nl/></table></doclang>")
        XCTAssertTrue(ragged.isPartial)
        XCTAssertEqual(ragged.parsed.text, "A\tB\nC")
        XCTAssertNil(ragged.parsed.blocks[0].table)
        let malformed = try DocLangParser.parse(
            "<doclang><table><fcel/>A<lcel/><nl/><ucel/><fcel/>B<nl/></table></doclang>")
        XCTAssertTrue(malformed.isPartial)
        XCTAssertEqual(malformed.parsed.text, "A\nB")
        let excluded = try DocLangParser.parse(
            "<doclang><table><fcel/><unknown>secret</unknown><nl/></table><text>safe</text></doclang>")
        XCTAssertTrue(excluded.isPartial)
        XCTAssertEqual(excluded.parsed.text, "safe")
    }

    func testSpanValidationAndLegacyEncoding() throws {
        let anchor = try DoclingTableCell(kind: .data, text: "A", rowSpan: 2, columnSpan: 2)
        let empty = try DoclingTableCell(kind: .empty, text: "")
        let text = "A\t\n\t"
        XCTAssertNoThrow(
            try DoclingBlock(
                kind: .table, text: text, table: [[anchor, empty], [empty, empty]], textByteStart: 0,
                textByteEnd: text.utf8.count))
        let wrong = try DoclingTableCell(kind: .data, text: "dup")
        XCTAssertThrowsError(
            try DoclingBlock(
                kind: .table, text: "A\tdup\n\t", table: [[anchor, wrong], [empty, empty]], textByteStart: 0,
                textByteEnd: 7))
        XCTAssertThrowsError(
            try DoclingBlock(kind: .table, text: "A", table: [[anchor]], textByteStart: 0, textByteEnd: 1))
        let encoded = String(
            decoding: try JSONEncoder().encode(try DoclingTableCell(kind: .data, text: "legacy")),
            as: UTF8.self)
        XCTAssertFalse(encoded.contains("Span"))
    }

    func testWideAndTallTablesRetainOnlyUnstructuredText() throws {
        let wide =
            "<doclang><table>" + String(repeating: "<fcel/>word", count: 33) + "<nl/></table></doclang>"
        let tall = "<doclang><table>" + String(repeating: "<fcel/>row<nl/>", count: 33) + "</table></doclang>"
        for raw in [wide, tall] {
            let projection = try DocLangParser.parse(raw)
            XCTAssertTrue(projection.isPartial)
            XCTAssertEqual(projection.parsed.blocks[0].kind, .text)
            XCTAssertNil(projection.parsed.blocks[0].table)
            XCTAssertEqual(
                projection.parsed.text.split(whereSeparator: { $0 == "\t" || $0 == "\n" }).count, 33)
        }
    }

    func testCornerAndLegacyAdmission() throws {
        let page = try DocLangParser.parse(
            "<doclang><table><corn/>Corner<ched/>Heading<nl/></table></doclang>")
        XCTAssertFalse(page.isPartial)
        XCTAssertEqual(page.parsed.blocks[0].table?[0][0].kind, .cornerHeader)
        XCTAssertThrowsError(try DoclingDocTagsParser.parse("<doctag><otsl><corn>Corner<nl></otsl></doctag>"))
    }

    func testInteriorContinuationMustBeCross() throws {
        for token in ["lcel", "ucel"] {
            let raw = "<doclang><table><fcel/>A<lcel/><nl/><ucel/><\(token)/><nl/></table></doclang>"
            let page = try DocLangParser.parse(raw)
            XCTAssertTrue(page.isPartial)
            XCTAssertEqual(page.parsed.text, "A")
            XCTAssertNil(page.parsed.blocks[0].table)
        }
    }

    func testCellTextWrapperAllowsSurroundingWhitespace() throws {
        let page = try DocLangParser.parse(
            "<doclang><table><fcel/> <text>first <bold>inside</bold></text> <fcel/>second<nl/></table></doclang>"
        )
        XCTAssertFalse(page.isPartial)
        XCTAssertEqual(page.parsed.text, "first inside\tsecond")
    }

    func testMarkerAttributesAndNamespacesAreRejected() throws {
        for marker in ["<fcel bogus=\"x\"/>", "<fcel xmlns=\"urn:foreign\"/>"] {
            let raw = "<doclang><table>\(marker)secret<nl/></table><text>safe</text></doclang>"
            let page = try DocLangParser.parse(raw)
            XCTAssertTrue(page.isPartial)
            XCTAssertEqual(page.parsed.text, "safe")
        }
    }
}
