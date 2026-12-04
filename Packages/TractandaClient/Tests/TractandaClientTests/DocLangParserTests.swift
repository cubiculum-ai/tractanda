import XCTest

@testable import TractandaClient

final class DocLangParserTests: XCTestCase {
    func testGraniteSparseControlAndGeometry() throws {
        // Exact 500M BF16 transcript from controls/v2-500m-bf16/sparse-01.doclang.
        let raw =
            #"<doclang><heading level="2"><location value="73"/><location value="109"/><location value="340"/><location value="132"/>Reference Inventory</heading><text><location value="74"/><location value="153"/><location value="311"/><location value="183"/>Three boxes arrived on Tuesday. Record 42017 is closed.</text></doclang>"#
        let result = try DocLangParser.parse(raw)
        XCTAssertFalse(result.isPartial)
        XCTAssertEqual(Array(try XCTUnwrap(result.parsed.rawDocLang).utf8), Array(raw.utf8))
        XCTAssertTrue(result.parsed.rawDocTags.isEmpty)
        XCTAssertEqual(
            result.parsed.text, "Reference Inventory\nThree boxes arrived on Tuesday. Record 42017 is closed."
        )
        XCTAssertEqual(result.parsed.blocks.map(\.kind), [.sectionHeader, .text])
        XCTAssertEqual(result.parsed.blocks[0].headingLevel, 1)
        // Independent expected coordinates: multiply by .9765625, round to nearest.
        XCTAssertEqual(
            result.parsed.blocks.map(\.location),
            [
                try DoclingBoundingBox(left: 71, top: 106, right: 332, bottom: 129),
                try DoclingBoundingBox(left: 72, top: 149, right: 304, bottom: 179),
            ])
        XCTAssertNoThrow(try result.parsed.validate())
    }

    func testFormattingLiteralWhitespaceEscapesAndUTF8Ranges() throws {
        let raw = #"""
            <doclang version="0.9"><heading>Title</heading>
            <text>  α <bold> bold </bold> <italic> and </italic><formula><![CDATA[x<y&z]]></formula>.
            OCR i<10 and p < 0.05; &amp;lt; &#x1F680; &N;.</text>
            <code><label value="Swift"/><content><![CDATA[if x < y {
              print("<b>")
            }]]></content></code>
            </doclang>
            """#
        let result = try DocLangParser.parse(raw)
        XCTAssertFalse(result.isPartial)
        XCTAssertEqual(Array(try XCTUnwrap(result.parsed.rawDocLang).utf8), Array(raw.utf8))
        XCTAssertEqual(result.parsed.blocks.map(\.kind), [.title, .text, .code])
        XCTAssertEqual(result.parsed.blocks[1].text, "α bold and x<y&z. OCR i<10 and p < 0.05; &lt; 🚀 &N;.")
        XCTAssertEqual(result.parsed.blocks[2].text, "if x < y {\n  print(\"<b>\")\n}")
        let bytes = Array(result.parsed.text.utf8)
        for block in result.parsed.blocks {
            XCTAssertEqual(Array(bytes[block.textByteStart..<block.textByteEnd]), Array(block.text.utf8))
        }
    }

    func testListMarkerNestedItemsAndPictureText() throws {
        let raw = #"""
            <doclang><list class="ordered">
            <ldiv><marker>1.</marker></ldiv>
            <location value="0"/><location value="10"/><location value="511"/><location value="511"/>Alpha
            <list><ldiv/><text>Nested</text></list>
            <ldiv/><text><!-- inline formatting -->Final <bold>item</bold></text>
            </list><picture><label value="diagram"/>
            <caption>Printed caption</caption><description>Generated metadata</description>
            <src uri="file:///private/anything"/><text>Printed label</text>
            </picture></doclang>
            """#
        let result = try DocLangParser.parse(raw)
        XCTAssertFalse(result.isPartial)
        XCTAssertEqual(result.parsed.blocks.map(\.kind), [.listItem, .listItem, .listItem, .caption, .text])
        XCTAssertEqual(result.parsed.text, "1. Alpha\nNested\nFinal item\nPrinted caption\nPrinted label")
        XCTAssertEqual(
            result.parsed.blocks[0].location,
            try DoclingBoundingBox(left: 0, top: 10, right: 499, bottom: 499))
        XCTAssertNil(result.parsed.blocks[1].location)
    }

    func testInvalidRegionsCannotPromoteTextOrGeometry() throws {
        let raw = #"""
            <doclang>
            <unknown><text>hidden within unknown block</text></unknown>
            <text>unsupported region <unknown>hidden inline</unknown> trailing text</text>
            <text><location value="400"/><location value="0"/><location value="20"/><location value="10"/>inverted</text>
            <text><location value="0"/><location value="0"/><location value="512"/><location value="10"/>outside</text>
            <text>retained</text>
            </doclang>
            """#
        let result = try DocLangParser.parse(raw)
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.parsed.text, "retained")
        XCTAssertNil(result.parsed.blocks[0].location)
        XCTAssertThrowsError(
            try DocLangParser.parse("<doclang><unknown>nothing supported</unknown></doclang>"))
    }

    func testAlternatePageAndCoordinateResolutions() throws {
        let raw = #"""
            <doclang><head><default_resolution width="1024" height="1000"/></head>
            <text><location value="256"/><location value="100"/>
            <location value="150" resolution="200"/><location value="600" resolution="800"/>
            Alternate grid</text>
            <text><location value="6001" resolution="12000"/><location value="100"/>
            <location value="6000" resolution="12000"/><location value="600" resolution="800"/>
            Inverted before rounding</text></doclang>
            """#
        let result = try DocLangParser.parse(raw)
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.parsed.text, "Alternate grid")
        XCTAssertEqual(
            result.parsed.blocks.first?.location,
            try DoclingBoundingBox(left: 125, top: 50, right: 375, bottom: 375))
    }

    func testListRejectsForeignTextAndInvalidMarkerAttributes() throws {
        let raw = #"""
            <doclang xmlns="https://www.doclang.ai/ns/v0"><list class="ordered">
            <ldiv/><text xmlns="urn:foreign">Foreign item</text>
            <ldiv><marker xmlns="urn:foreign">Foreign marker</marker></ldiv><text>First</text>
            <ldiv><marker invented="yes">Invalid marker</marker></ldiv><text>Second</text>
            <ldiv><marker>3.</marker></ldiv><text>Third</text>
            </list></doclang>
            """#
        let result = try DocLangParser.parse(raw)
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.parsed.blocks.map(\.kind), [.listItem, .listItem, .listItem])
        XCTAssertEqual(result.parsed.text, "First\nSecond\n3. Third")
    }

    func testForeignHeadAndResolutionCannotChangeBoxes() throws {
        let foreignHeaders = [
            #"<head xmlns="urn:foreign"><default_resolution width="1024"/><text>Foreign</text></head>"#,
            #"<head><default_resolution xmlns="urn:foreign" width="1024"/></head>"#,
        ]
        let text = #"""
            <text><location value="128"/><location value="128"/>
            <location value="384"/><location value="384"/>Retained</text>
            """#
        let box = try DoclingBoundingBox(left: 125, top: 125, right: 375, bottom: 375)
        for header in foreignHeaders {
            let result = try DocLangParser.parse("<doclang>" + header + text + "</doclang>")
            XCTAssertTrue(result.isPartial)
            XCTAssertEqual(result.parsed.text, "Retained")
            XCTAssertEqual(result.parsed.blocks.map(\.location), [box])
        }
    }

    func testForeignCellWrapperIsExcludedAndCustomMetadataIsOpaque() throws {
        let raw = #"""
            <doclang>
            <table><fcel/><text xmlns="urn:foreign">Foreign cell</text><nl/></table>
            <text><custom xmlns="urn:extension">
            <location value="10"/><caption>Foreign caption</caption><text>Foreign text</text>
            </custom>Retained</text>
            </doclang>
            """#
        let result = try DocLangParser.parse(raw)
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.parsed.text, "Retained")
        XCTAssertNil(result.parsed.blocks.first?.location)
    }

    func testZeroDefaultAxisRequiresAnExplicitCoordinateResolution() throws {
        let raw = #"""
            <doclang><head><default_resolution width="0"/></head>
            <text><location value="100" resolution="400"/><location value="128"/>
            <location value="300" resolution="400"/><location value="384"/>Explicit</text>
            <text><location value="0"/><location value="128"/>
            <location value="300" resolution="400"/><location value="384"/>Unset horizontal axis</text>
            <text>Unplaced</text>
            </doclang>
            """#
        let result = try DocLangParser.parse(raw)
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.parsed.text, "Explicit\nUnplaced")
        XCTAssertEqual(
            result.parsed.blocks.first?.location,
            try DoclingBoundingBox(left: 125, top: 125, right: 375, bottom: 375))
        XCTAssertNil(result.parsed.blocks.last?.location)
    }

    func testRaggedTableKeepsReadableCellsWithItsOwnBox() throws {
        let raw = #"""
            <doclang><table>
            <location value="1"/><location value="2"/><location value="256"/><location value="256"/>
            <caption>Printed table caption</caption>
            <ched/>Name<ched/>Count<nl/>
            <fcel/>Orchard<nl/>
            </table></doclang>
            """#
        let result = try DocLangParser.parse(raw)
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.parsed.blocks.map(\.kind), [.caption, .text])
        XCTAssertEqual(result.parsed.blocks[1].text, "Name\tCount\nOrchard")
        XCTAssertNil(result.parsed.blocks[1].table)
        XCTAssertEqual(
            result.parsed.blocks[1].location,
            try DoclingBoundingBox(left: 1, top: 2, right: 250, bottom: 250))
    }

    func testRejectsUnboundedOrUnscopedInput() throws {
        let cases = [
            #"<!DOCTYPE doclang [<!ENTITY x SYSTEM "file:///private/secret">]><doclang><text>&x;</text></doclang>"#,
            "<doclang><text>readable</text><unknown><text>nested</text></doclang>",
            "<doclang><text>readable</text><text>truncated",
            "<doclang><text>first page</text><page_break/><text>second page</text></doclang>",
            "<doclang></doclang><doclang><text>second root</text></doclang>",
            "<doclang><text>&#0;</text></doclang>",
            #"<doclang><head><default_resolution width="2147483648"/></head><text>wrong grid</text></doclang>"#,
            "<doclang>" + String(repeating: "<group>", count: 40) + String(repeating: "</group>", count: 40)
                + "</doclang>",
            "<doclang><text>" + String(repeating: "a", count: DoclingParsedPage.maximumRawBytes)
                + "</text></doclang>",
            "<doclang><text>" + String(repeating: "a", count: DoclingParsedPage.maximumTextBytes + 1)
                + "</text></doclang>",
        ]
        for raw in cases {
            XCTAssertThrowsError(try DocLangParser.parse(raw), String(raw.prefix(100)))
        }
        XCTAssertFalse(try DocLangParser.parse("<doclang/>").isPartial)
        let picture = try DocLangParser.parse(#"<doclang><picture><label value="logo"/></picture></doclang>"#)
        XCTAssertFalse(picture.isPartial)
        XCTAssertTrue(picture.parsed.blocks.isEmpty)
    }
}
