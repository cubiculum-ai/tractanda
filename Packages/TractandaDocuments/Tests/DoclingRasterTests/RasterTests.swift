import DoclingRaster
import Foundation
import XCTest

#if TRACTANDA_DOCLING_V2 || !os(Linux)
    #if os(Linux)
        import Crypto
    #else
        import CryptoKit
    #endif
#endif

final class RasterTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }
    func testPoolOpenControlRejectsUnconfinedAndUnversionedInput() throws {
        let valid: [String: Any] = [
            "protocol": NativeWorkerProtocol.poolName, "method": "open",
            "sourcePath": "/owned/original", "bindingPath": "/owned/binding",
        ]
        let opened = try NativeWorkerProtocol.poolOpen(JSONSerialization.data(withJSONObject: valid))
        XCTAssertEqual(opened.sourcePath, "/owned/original")
        XCTAssertEqual(opened.bindingPath, "/owned/binding")
        for (key, value) in [
            ("protocol", "unknown"), ("method", "convertPage"),
            ("sourcePath", "relative"), ("bindingPath", "/" + String(repeating: "x", count: 4096)),
            ("sourcePath", "/bad\0path"), ("extra", "forbidden"),
        ] {
            var invalid = valid
            invalid[key] = value
            XCTAssertThrowsError(
                try NativeWorkerProtocol.poolOpen(JSONSerialization.data(withJSONObject: invalid)))
        }
    }
    func testOpaqueWhiteAlphaAndGeometry() throws {
        let pages = try DoclingRasterizer.rasterize(
            Data(contentsOf: fixture("alpha.png")), mediaType: "image/png")
        let page = try XCTUnwrap(pages.first)
        XCTAssertEqual(page.renderedCropBounds, [0, 0, 2048, 2048])
        XCTAssertEqual(page.geometry.sourceWidth, 1)
        XCTAssertTrue(page.rgb.bytes.allSatisfy { $0 == 255 })
    }
    func testPNGAndJPEGKeepTopDownRGB() throws {
        let png = try XCTUnwrap(
            DoclingRasterizer.rasterize(Data(contentsOf: fixture("rgb.png")), mediaType: "image/png").first)
        XCTAssertEqual(png.renderedCropBounds, [0, 512, 2048, 1536])
        XCTAssertEqual(png.rgb.width, 2048)
        XCTAssertEqual(png.rgb.height, 1024)
        let first = (png.rgb.height / 2 * png.rgb.width + png.rgb.width / 8) * 3
        let last = (png.rgb.height / 2 * png.rgb.width + png.rgb.width * 7 / 8) * 3
        XCTAssertGreaterThan(png.rgb.bytes[first], png.rgb.bytes[first + 2])
        XCTAssertGreaterThan(png.rgb.bytes[last + 2], png.rgb.bytes[last])
        let jpeg = try XCTUnwrap(
            DoclingRasterizer.rasterize(Data(contentsOf: fixture("gray.jpg")), mediaType: "image/jpeg").first)
        XCTAssertTrue(jpeg.rgb.bytes.allSatisfy { (127...129).contains($0) })
    }
    func testEmbeddedLinearICCIsConvertedToSRGB() throws {
        let page = try XCTUnwrap(
            DoclingRasterizer.rasterize(
                Data(contentsOf: fixture("linear-profile.png")), mediaType: "image/png"
            ).first)
        let center = (page.rgb.height / 2 * page.rgb.width + page.rgb.width / 2) * 3
        for channel in 0..<3 { XCTAssertTrue((185...190).contains(page.rgb.bytes[center + channel])) }
    }

    #if TRACTANDA_DOCLING_V2 || !os(Linux)
        func testNativePNGGeometryAndDescriptorMatchOriginal() throws {
            let original = try fixture("native-size.png")
            let data = try Data(contentsOf: original)
            XCTAssertEqual(
                SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                "74a13d0e7dfc2bec93a0f9816f20c1d398aad3e446a4cb4c20590da51c67de89")
            let page = try XCTUnwrap(
                DoclingRasterizer.rasterize(data, mediaType: "image/png", preserveImageSize: true).first)
            XCTAssertEqual(page.geometry.sourceWidth, 768)
            XCTAssertEqual(page.geometry.sourceHeight, 1024)
            XCTAssertEqual(page.geometry.canvasWidth, 768)
            XCTAssertEqual(page.geometry.canvasHeight, 1024)
            XCTAssertEqual(page.geometry.scale, 1)
            XCTAssertEqual(page.geometry.contentLeft, 0)
            XCTAssertEqual(page.geometry.contentTop, 0)
            XCTAssertEqual(page.geometry.contentWidth, 768)
            XCTAssertEqual(page.geometry.contentHeight, 1024)
            XCTAssertEqual([page.rgb.width, page.rgb.height], [768, 1024])
            XCTAssertEqual(page.renderedCropBounds, [0, 0, 768, 1024])
            XCTAssertEqual(
                page.renderedCanvasSHA256,
                "7b2761758741c08b0abc5cee3a6c6aa27348bfdc145a6b20a8f510ff55feb6eb")
            let session = try DoclingFileRasterSession.open(
                at: original, mediaType: "image/png", expected: nil)
            defer { session.close() }
            XCTAssertEqual(session.fileIdentity.byteCount, Int64(data.count))
            XCTAssertEqual(try session.render(pageNumber: 1, preserveImageSize: true), page)
            let legacy = try session.render(pageNumber: 1)
            XCTAssertEqual([legacy.rgb.width, legacy.rgb.height], [1536, 2048])
            XCTAssertEqual(try DoclingRasterizer.rasterize(data, mediaType: "image/png").first, legacy)
        }

        func testNativeJPEGAndPNGStillApplyAdmissionAndOpaqueColor() throws {
            let jpeg = try XCTUnwrap(
                DoclingRasterizer.rasterize(
                    Data(contentsOf: fixture("gray.jpg")), mediaType: "image/jpeg", preserveImageSize: true
                ).first)
            XCTAssertEqual(jpeg.renderedCropBounds, [0, 0, 1, 1])
            XCTAssertEqual(jpeg.rgb.bytes.count, 3)
            XCTAssertTrue(jpeg.rgb.bytes.allSatisfy { (127...129).contains($0) })
            let alpha = try XCTUnwrap(
                DoclingRasterizer.rasterize(
                    Data(contentsOf: fixture("alpha.png")), mediaType: "image/png", preserveImageSize: true
                ).first)
            XCTAssertEqual(Array(alpha.rgb.bytes), [255, 255, 255])
            for (name, media) in [("orientation.jpg", "image/jpeg"), ("animated.png", "image/png")] {
                XCTAssertThrowsError(
                    try DoclingRasterizer.rasterize(
                        Data(contentsOf: fixture(name)), mediaType: media, preserveImageSize: true))
            }
        }
    #endif

    func testUnsupportedFramesOrientationAndMedia() throws {
        for (name, media) in [
            ("orientation.png", "image/png"), ("orientation.jpg", "image/jpeg"),
            ("animated.png", "image/png"),
        ] {
            XCTAssertThrowsError(
                try DoclingRasterizer.rasterize(Data(contentsOf: fixture(name)), mediaType: media))
        }
        XCTAssertThrowsError(
            try DoclingRasterizer.rasterize(Data(contentsOf: fixture("gray.jpg")), mediaType: "image/png"))
        let truncated = try Data(contentsOf: fixture("rgb.png")).prefix(30)
        XCTAssertThrowsError(try DoclingRasterizer.rasterize(Data(truncated), mediaType: "image/png"))
    }
    func testLazyArbitraryPagesCropOriginRotationAndClose() throws {
        let session = try DoclingRasterizer.openPDF(at: fixture("three-pages.pdf"))
        defer { session.close() }
        XCTAssertEqual(session.pageCount, 3)
        let third = try session.render(pageNumber: 3)
        let second = try session.render(pageNumber: 2)
        let first = try session.render(pageNumber: 1)
        let file = try DoclingFileRasterSession.open(
            at: fixture("three-pages.pdf"), mediaType: "application/pdf", expected: nil)
        defer { file.close() }
        XCTAssertEqual(try file.render(pageNumber: 1, preserveImageSize: true), first)
        XCTAssertEqual(first.geometry.sourceOriginX, 10)
        XCTAssertEqual(first.geometry.sourceOriginY, 20)
        XCTAssertEqual(first.renderedCropBounds, [512, 0, 1536, 2048])
        XCTAssertEqual(second.geometry.sourceRotation, 90)
        XCTAssertEqual(second.geometry.displayWidth, 200)
        XCTAssertEqual(second.geometry.displayHeight, 100)
        XCTAssertEqual(second.renderedCropBounds, [0, 512, 2048, 1536])
        let center = (third.rgb.height / 2 * third.rgb.width + third.rgb.width / 2) * 3
        XCTAssertEqual(Array(third.rgb.bytes[center..<center + 3]), [0, 255, 0])
        XCTAssertThrowsError(try session.render(pageNumber: 0))
        XCTAssertThrowsError(try session.render(pageNumber: 4))
        session.close()
        session.close()
        XCTAssertThrowsError(try session.render(pageNumber: 1))
        XCTAssertThrowsError(
            try DoclingRasterizer.rasterize(
                Data(contentsOf: fixture("three-pages.pdf")), mediaType: "application/pdf"))
    }
    func testNoFollowIdentityAndChangedDescriptor() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "docling-raster-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original.pdf")
        let link = root.appendingPathComponent("link.pdf")
        try FileManager.default.copyItem(at: fixture("three-pages.pdf"), to: original)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        XCTAssertThrowsError(
            try DoclingFileRasterSession.open(at: link, mediaType: "application/pdf", expected: nil))
        let session = try DoclingFileRasterSession.open(
            at: original, mediaType: "application/pdf", expected: nil)
        defer { session.close() }
        let identity = session.fileIdentity
        let foreign = NativeSourceFileIdentity(
            device: identity.device, inode: identity.inode ^ 1,
            byteCount: identity.byteCount, mode: identity.mode, uid: identity.uid, gid: identity.gid,
            modificationSeconds: identity.modificationSeconds,
            modificationNanoseconds: identity.modificationNanoseconds)
        XCTAssertThrowsError(
            try DoclingFileRasterSession.open(at: original, mediaType: "application/pdf", expected: foreign))
        let file = try FileHandle(forWritingTo: original)
        defer { try? file.close() }
        try file.truncate(atOffset: 1)
        try file.synchronize()
        XCTAssertThrowsError(try session.validateSource())
        XCTAssertThrowsError(try session.render(pageNumber: 1))
    }
}
