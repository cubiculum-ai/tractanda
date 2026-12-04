import DoclingRGB
import Foundation
import TractandaClient

#if os(Linux)
    import Crypto
#else
    import CryptoKit
#endif

extension DocumentRasterPage {
    static func nativeImage(_ rgb: PackedRGB8) throws -> Self {
        let width = Double(rgb.width)
        let height = Double(rgb.height)
        let geometry = try DocumentPageGeometry(
            sourceWidth: width, sourceHeight: height, sourceUnit: "pixel",
            displayWidth: width, displayHeight: height,
            canvasWidth: rgb.width, canvasHeight: rgb.height,
            contentLeft: 0, contentTop: 0, contentWidth: width, contentHeight: height)
        return Self(
            pageNumber: 1, geometry: geometry, rgb: rgb,
            renderedCanvasSHA256: SHA256.hash(data: rgb.bytes).map { String(format: "%02x", $0) }.joined(),
            renderedCropBounds: [0, 0, rgb.width, rgb.height])
    }
}
