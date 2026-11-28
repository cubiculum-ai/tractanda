import Foundation
import XCTest

@testable import TractandaCore

final class DoclingDocTagsParserTests: XCTestCase {
    private let retainedSample = """
        <doctag><section_header_level_1><loc_28><loc_34><loc_266><loc_60>SYNTHETIC PAGE</section_header_level_1>
        <text><loc_28><loc_80><loc_175><loc_123>ALPHA-17</text>
        <text><loc_28><loc_127><loc_139><loc_155>BETA-29</text>
        <otsl><loc_28><loc_203><loc_470><loc_356><ched>LEFT<ched>RIGHT<nl><fcel>17<fcel>29<nl></otsl>
        </doctag>
        """

    func testParsesRetainedSuccessfulSampleAndTable() throws {
        let fixture = retainedSample
        let page = try DoclingDocTagsParser.parse(fixture)
        XCTAssertEqual(page.rawDocTags.utf8.count, 320)
        XCTAssertEqual(page.blocks.count, 4)
        XCTAssertEqual(page.blocks[0].kind, .sectionHeader)
        XCTAssertEqual(page.blocks[0].headingLevel, 1)
        XCTAssertEqual(page.blocks[0].location?.left, 28)
        XCTAssertEqual(page.blocks[3].table?.map { $0.map(\.text) }, [["LEFT", "RIGHT"], ["17", "29"]])
        XCTAssertEqual(page.blocks[3].table?.first?.map(\.kind), [.columnHeader, .columnHeader])
        XCTAssertEqual(page.blocks.map(\.textByteStart), [0, 15, 24, 32])
        XCTAssertEqual(page.blocks.map(\.textByteEnd), [14, 23, 31, 48])
        XCTAssertEqual(page.text, "SYNTHETIC PAGE\nALPHA-17\nBETA-29\nLEFT\tRIGHT\n17\t29")
    }

    func testAcceptsEveryDeclaredFlatBlockTagAndSectionLevel() throws {
        let tags =
            ["title", "text", "caption", "footnote", "list_item", "page_header", "page_footer"]
            + (0...5).map { "section_header_level_\($0)" }
        let body = tags.map { "<\($0)>x</\($0)>" }.joined()
        let page = try DoclingDocTagsParser.parse("<doctag>\(body)</doctag>")
        XCTAssertEqual(page.blocks.count, tags.count)
        XCTAssertEqual(page.blocks.map(\.text), Array(repeating: "x", count: tags.count))
        XCTAssertEqual(page.blocks[7].headingLevel, 0)
        XCTAssertEqual(page.blocks[12].headingLevel, 5)
    }

    func testPreservesUnicodeTabsAndNewlinesWithUTF8Ranges() throws {
        let page = try DoclingDocTagsParser.parse(
            "<doctag><text>é🙂\tfirst\nsecond</text><caption>λ</caption></doctag>")
        XCTAssertEqual(page.text, "é🙂\tfirst\nsecond\nλ")
        XCTAssertEqual(page.blocks[0].textByteStart, 0)
        XCTAssertEqual(page.blocks[0].textByteEnd, "é🙂\tfirst\nsecond".utf8.count)
        XCTAssertEqual(page.blocks[1].textByteStart, "é🙂\tfirst\nsecond".utf8.count + 1)
        XCTAssertEqual(page.blocks[1].textByteEnd, page.text.utf8.count)
    }

    func testReplaysCapturedLinuxPNGCodeBlocks() throws {
        let captures = [
            "SYNTHETIC ALPHA PAGE\n\nANCHOR LEFT 17\n\nPARAGRAPH SCALE CHECK\n\nANCHORRIGHT 29\n",
            "\n\nSYNTHETIC ALPHA PAGE\n\nANCHOR LEFT 17\n\nPARAGRAPH SCALE CHECK\n\nANCHOR RIGHT 29\n",
        ]
        for expectedText in captures {
            let raw = "<doctag><code><loc_0><loc_0><loc_500><loc_500><_SQL_>\(expectedText)</code>\n</doctag>"
            let page = try DoclingDocTagsParser.parse(Data(raw.utf8), profile: .codeBlocks)
            XCTAssertEqual(Data(page.rawDocTags.utf8), Data(raw.utf8))
            XCTAssertEqual(Data(page.text.utf8), Data(expectedText.utf8))
            XCTAssertEqual(page.blocks.count, 1)
            let block = try XCTUnwrap(page.blocks.first)
            XCTAssertEqual(block.kind, .code)
            XCTAssertEqual(block.location, try DoclingBoundingBox(left: 0, top: 0, right: 500, bottom: 500))
            XCTAssertEqual(block.textByteStart, 0)
            XCTAssertEqual(block.textByteEnd, expectedText.utf8.count)
            XCTAssertThrowsError(try DoclingDocTagsParser.parse(raw, profile: .legacy))
        }
    }

    func testCodePreservesLiteralWhitespaceAndEntitiesWithUTF8Ranges() throws {
        let expectedCode = "\r\n\t  e\u{301}🙂 &lt;_SQL_&gt; &amp; >  \r\n\r\n\t"
        for marker in ["", "<_C#_>", "<_C++_>", "<_Python_>", "<_unknown_>"] {
            let raw =
                "<doctag><text>head</text><code>\(marker)\(expectedCode)</code><caption>end</caption></doctag>"
            let page = try DoclingDocTagsParser.parse(raw, profile: .codeBlocks)
            XCTAssertEqual(Data(page.text.utf8), Data("head\n\(expectedCode)\nend".utf8))
            XCTAssertEqual(Data(page.blocks[1].text.utf8), Data(expectedCode.utf8))
            XCTAssertEqual(page.blocks.map(\.textByteStart), [0, 5, 6 + expectedCode.utf8.count])
            XCTAssertEqual(
                page.blocks.map(\.textByteEnd), [4, 5 + expectedCode.utf8.count, page.text.utf8.count])
            XCTAssertNil(page.blocks[1].location)
            XCTAssertNil(page.blocks[1].table)
            let roundTrip = try JSONDecoder().decode(DoclingParsedPage.self, from: JSONEncoder().encode(page))
            try roundTrip.validate()
            XCTAssertEqual(roundTrip, page)
        }
    }

    func testCodePreservesUnambiguousLessThanComparisons() throws {
        let code = "<= 2\r\nx < 2 && n<=m && i<10 && j<2.5 && left<right && other>0\n1 << 2"
        for prefix in ["", "<_Python_>"] {
            let page = try DoclingDocTagsParser.parse(
                "<doctag><code>\(prefix)\(code)</code></doctag>", profile: .codeBlocks)
            XCTAssertEqual(Data(page.text.utf8), Data(code.utf8))
        }
        XCTAssertThrowsError(
            try DoclingDocTagsParser.parse("<doctag><text>x < 2</text></doctag>", profile: .codeBlocks))
    }

    func testCodeRejectsMisplacedOrUnknownClassifierAndOtherMarkup() {
        let bodies = [
            "<code><_MadeUp_>x</code>",
            "<code><_Kotlin_>x</code>",
            "<code><_sql_>x</code>",
            "<code><_SQL_><_Python_>x</code>",
            "<code><_SQL_><loc_0><loc_0><loc_1><loc_1>x</code>",
            "<code><loc_0><loc_0><_SQL_>x</code>",
            "<code>\n<_SQL_>x</code>",
            "<code><_SQL_>x<text>nested</text></code>",
            "<code><_SQL_>x<2>y</code>",
            "<code>x < 2<text>nested</text></code>",
            "<code><_SQL_>x</text>",
            "<code><_SQL_>x",
            "<text><_SQL_>x</text>",
        ]
        for body in bodies {
            let raw = "<doctag>\(body)</doctag>"
            XCTAssertThrowsError(try DoclingDocTagsParser.parse(raw, profile: .codeBlocks), raw)
        }
    }

    func testAcceptsEmptyRootNoLocationAndValidUTF8Data() throws {
        let empty = try DoclingDocTagsParser.parse(Data("<doctag></doctag>".utf8))
        XCTAssertTrue(empty.blocks.isEmpty)
        XCTAssertEqual(empty.text, "")
        let noLocation = try DoclingDocTagsParser.parse("  <doctag><text>ok</text></doctag> \n")
        XCTAssertNil(noLocation.blocks[0].location)
        XCTAssertEqual(noLocation.rawDocTags, "  <doctag><text>ok</text></doctag> \n")
    }

    func testRejectsInvalidUTF8AndByteOrderMark() {
        XCTAssertThrowsError(try DoclingDocTagsParser.parse(Data([0x3C, 0xFF, 0x3E])))
        XCTAssertThrowsError(try DoclingDocTagsParser.parse("\u{FEFF}<doctag></doctag>"))
        XCTAssertThrowsError(try DoclingDocTagsParser.parse(Data("\u{FEFF}<doctag></doctag>".utf8)))
    }

    func testUntrustedMarkerErrorsStayBoundedAndPrintable() {
        for marker in [String(repeating: "a", count: 200_000), "text\u{1B}[31m"] {
            XCTAssertThrowsError(try DoclingDocTagsParser.parse("<doctag><\(marker)></doctag>")) { error in
                let message = (error as? TractandaError)?.message ?? String(describing: error)
                XCTAssertLessThan(message.utf8.count, 256)
                XCTAssertFalse(message.contains("\u{1B}"))
            }
        }
    }

    func testRejectsUnknownNestedMismatchedTruncatedAndDuplicateMarkup() {
        let rejected = [
            "<doctag><picture>x</picture></doctag>",
            "<doctag><text>a<inline>b</inline></text></doctag>",
            "<doctag><text>x</caption></doctag>",
            "<doctag><text>x</text>",
            "<doctag><text>x</text></doctag><doctag></doctag>",
            "<doctag>stray<text>x</text></doctag>",
            "<doctag><text>x</text><",
        ]
        for raw in rejected { XCTAssertThrowsError(try DoclingDocTagsParser.parse(raw), raw) }
    }

    func testLocationExtremaAndRejectsMalformedOrReversedBoxes() throws {
        let valid = try DoclingDocTagsParser.parse(
            "<doctag><text><loc_0><loc_0><loc_499><loc_499>x</text></doctag>")
        XCTAssertEqual(valid.blocks[0].location?.right, 499)
        let atBoundary = "<doctag><text><loc_0><loc_0><loc_500><loc_500>x</text></doctag>"
        XCTAssertEqual(
            try DoclingDocTagsParser.parse(atBoundary, profile: .codeBlocks).blocks[0].location?.right, 500)
        XCTAssertThrowsError(try DoclingDocTagsParser.parse(atBoundary, profile: .legacy))
        XCTAssertThrowsError(try DoclingBoundingBox(left: 0, top: 0, right: 501, bottom: 500))
        for raw in [
            "<doctag><text><loc_0><loc_0><loc_499>x</text></doctag>",
            "<doctag><text><loc_0><loc_0><loc_501><loc_500>x</text></doctag>",
            "<doctag><text><loc_00><loc_0><loc_1><loc_1>x</text></doctag>",
            "<doctag><text><loc_0><loc_0><loc_1><loc_1><loc_2>x</text></doctag>",
            "<doctag><text><loc_-1><loc_0><loc_1><loc_1>x</text></doctag>",
            "<doctag><text><loc_2><loc_0><loc_1><loc_1>x</text></doctag>",
            "<doctag><text><loc_0></text></doctag>",
            "<doctag><text>x<loc_0><loc_0><loc_1><loc_1></text></doctag>",
        ] { XCTAssertThrowsError(try DoclingDocTagsParser.parse(raw), raw) }
    }

    func testSimpleTableCellKindsEmptyCellsAndRowSeparators() throws {
        let page = try DoclingDocTagsParser.parse(
            "<doctag><otsl><ched>H<rhed>R<nl><ecel><fcel>v<nl></otsl></doctag>")
        XCTAssertEqual(
            page.blocks[0].table?.map { $0.map(\.kind) },
            [[.columnHeader, .rowHeader], [.empty, .data]])
        XCTAssertEqual(page.blocks[0].text, "H\tR\n\tv")
        XCTAssertEqual(page.blocks[0].textByteEnd, page.text.utf8.count)
        let section = try DoclingDocTagsParser.parse(
            "<doctag><otsl><srow>Section<ecel><nl><fcel>v<ecel><nl></otsl></doctag>")
        XCTAssertEqual(section.blocks[0].table?.first?.map(\.kind), [.sectionRow, .empty])
    }

    func testRejectsSpansRaggedRowsEmptyCellsWithTextAndOverwideTables() {
        let rejected = [
            "<doctag><otsl><fcel>a<lcel><nl></otsl></doctag>",
            "<doctag><otsl><fcel>a<nl><fcel>b<fcel>c<nl></otsl></doctag>",
            "<doctag><otsl><ecel>x<nl></otsl></doctag>",
            "<doctag><otsl>\(String(repeating: "<fcel>x", count: 33))<nl></otsl></doctag>",
        ]
        for raw in rejected { XCTAssertThrowsError(try DoclingDocTagsParser.parse(raw), raw) }
    }

    func testEnforcesRawBlockAndPlainTextBudgetsWithSmallFixtures() {
        XCTAssertThrowsError(
            try DoclingDocTagsParser.parse(
                "<doctag>\(String(repeating: " ", count: 256 * 1024))</doctag>"))
        let manyBlocks = "<doctag>" + String(repeating: "<text></text>", count: 513) + "</doctag>"
        XCTAssertThrowsError(try DoclingDocTagsParser.parse(manyBlocks))
        let tooMuchText = "<doctag><text>\(String(repeating: "x", count: 64 * 1024 + 1))</text></doctag>"
        XCTAssertThrowsError(try DoclingDocTagsParser.parse(tooMuchText))
        let oversizedCode =
            "<doctag><code><_SQL_>\(String(repeating: "x", count: 64 * 1024 + 1))</code></doctag>"
        XCTAssertThrowsError(try DoclingDocTagsParser.parse(oversizedCode, profile: .codeBlocks))
        let tooManyRows =
            "<doctag><otsl>" + String(repeating: "<fcel>x<nl>", count: 33)
            + "</otsl></doctag>"
        XCTAssertThrowsError(try DoclingDocTagsParser.parse(tooManyRows))
    }
}
