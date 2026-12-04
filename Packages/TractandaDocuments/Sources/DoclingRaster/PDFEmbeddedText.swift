import Foundation
import TractandaClient

/// A PDF page can have selectable text without having a usable, visible text layer.
public enum PDFEmbeddedTextSelection: Sendable {
    case unavailable
    case empty
    case imageOnly
    case invisible
    case unmappable
    case ambiguousLayout
    case mixed
    case candidate(PDFEmbeddedTextPage)
}

struct PDFSourceTextLine: Sendable {
    let text: String
    let bounds: CGRect
}

public struct PDFEmbeddedTextPage: Sendable {
    static let maximumCharacters = DoclingParsedPage.maximumTextBytes

    let lines: [PDFSourceTextLine]
    let crop: CGRect
    let rotation: Int

    static func select(lines: [PDFSourceTextLine], crop: CGRect, rotation: Int) -> PDFEmbeddedTextSelection {
        var usable: [PDFSourceTextLine] = []
        var bytes = 0
        var letters = 0
        var badMapping = false
        var counts: [Unicode.Scalar: Int] = [:]
        for line in lines {
            // Selectable-text engines may insert padding between nearby text objects.
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let bounds = line.bounds.standardized
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.minX.isFinite,
                bounds.minY.isFinite, bounds.width > 0, bounds.height > 0
            else { return .unmappable }
            let clipped = crop.intersection(bounds)
            guard !clipped.isNull,
                clipped.width * clipped.height >= bounds.width * bounds.height * 0.9
            else { return .unmappable }
            for scalar in text.unicodeScalars {
                switch scalar.properties.generalCategory {
                case .privateUse, .unassigned:
                    badMapping = true
                case .control:
                    badMapping = badMapping || scalar != "\t"
                default:
                    badMapping = badMapping || scalar == "\u{fffd}"
                }
                if CharacterSet.alphanumerics.contains(scalar) {
                    letters += 1
                    counts[scalar, default: 0] += 1
                }
            }
            bytes += text.utf8.count + (usable.isEmpty ? 0 : 1)
            guard !badMapping, bytes <= DoclingParsedPage.maximumTextBytes,
                usable.count < DoclingParsedPage.maximumBlocks
            else { return .unmappable }
            usable.append(PDFSourceTextLine(text: text, bounds: clipped))
        }
        guard !usable.isEmpty else { return .empty }
        // Catch degenerate maps without making the policy depend on any language or vocabulary.
        guard letters > 0, letters < 32 || (counts.values.max() ?? 0) * 10 < letters * 9
        else { return .unmappable }
        guard let ordered = logicalOrder(usable) else { return .ambiguousLayout }
        return .candidate(PDFEmbeddedTextPage(lines: ordered, crop: crop, rotation: rotation))
    }

    private static let strongDirection = try? NSRegularExpression(
        pattern: #"([\p{bc=L}])|([\p{bc=R}\p{bc=AL}])"#)

    private static func logicalOrder(_ lines: [PDFSourceTextLine]) -> [PDFSourceTextLine]? {
        guard lines.count > 1 else { return lines }
        // Use the source writing axes independently of PDF viewer rotation. A
        // vertical or mixed writing orientation needs a different layout model.
        guard lines.allSatisfy({ $0.bounds.width > $0.bounds.height || $0.text.count <= 3 })
        else { return nil }
        let lineHeight = lines.map(\.bounds.height).sorted()[lines.count / 2]
        let gutter = lineHeight * 1.5
        let topDown: (PDFSourceTextLine, PDFSourceTextLine) -> Bool = {
            $0.bounds.midY == $1.bounds.midY
                ? $0.bounds.minX < $1.bounds.minX : $0.bounds.midY > $1.bounds.midY
        }

        var columns: [[PDFSourceTextLine]] = []
        var right = -Double.infinity
        for line in lines.sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
            if line.bounds.minX > right + gutter {
                columns.append([])
                right = line.bounds.maxX
            }
            columns[columns.count - 1].append(line)
            right = max(right, line.bounds.maxX)
        }
        let topFirst = lines.sorted(by: topDown)
        if columns.count == 1 {
            // A spanning block can connect otherwise separate lanes. Bare
            // line boxes cannot resolve the order when those lanes recur.
            for (index, line) in topFirst.enumerated() {
                for other in topFirst.dropFirst(index + 1) {
                    if line.bounds.midY - other.bounds.midY > lineHeight * 0.75 { break }
                    let gap =
                        max(line.bounds.minX, other.bounds.minX)
                        - min(line.bounds.maxX, other.bounds.maxX)
                    if gap > gutter { return nil }
                }
            }
            return topFirst
        }

        let envelopes = columns.map { $0.reduce(CGRect.null) { $0.union($1.bounds) } }
        var sharedBottom = -Double.infinity
        var sharedTop = Double.infinity
        for bounds in envelopes {
            sharedBottom = max(sharedBottom, bounds.minY)
            sharedTop = min(sharedTop, bounds.maxY)
        }
        let allVerticallyDisjoint = envelopes.enumerated().allSatisfy { index, bounds in
            envelopes.dropFirst(index + 1).allSatisfy { $0.maxY <= bounds.minY || $0.minY >= bounds.maxY }
        }
        if allVerticallyDisjoint { return topFirst }
        guard columns.count <= 3, columns.allSatisfy({ $0.count >= 2 }),
            sharedTop - sharedBottom >= lineHeight, let strongDirection
        else { return nil }

        var leftToRight = 0
        var rightToLeft = 0
        for line in lines {
            if let direction = strongDirection.firstMatch(
                in: line.text, range: NSRange(line.text.startIndex..., in: line.text))
            {
                if direction.range(at: 1).location != NSNotFound {
                    leftToRight += 1
                } else {
                    rightToLeft += 1
                }
            }
        }
        // Keep each engine's mapped character order within a line. Only the
        // sequence of clearly separated columns is inferred from direction.
        if leftToRight >= max(2, rightToLeft * 2) {
            return columns.flatMap { $0.sorted(by: topDown) }
        }
        if rightToLeft >= max(2, leftToRight * 2) {
            return columns.reversed().flatMap { $0.sorted(by: topDown) }
        }
        return nil
    }

    /// The backend reporting character boxes does not prove that the marks are painted.
    /// Require visible local contrast at each supplied line in the same raster used for citations.
    public func verifiedBlocks(in raster: DocumentRasterPage) -> [DocumentPDFTextBlock]? {
        let geometry = raster.geometry
        guard geometry.sourceUnit == "pdfPoint", geometry.sourceRotation == rotation,
            geometry.sourceWidth == crop.width, geometry.sourceHeight == crop.height,
            geometry.sourceOriginX == crop.minX, geometry.sourceOriginY == crop.minY
        else { return nil }

        return raster.rgb.bytes.withUnsafeBytes { bytes in
            var result: [DocumentPDFTextBlock] = []
            for line in lines {
                let box = canvasBounds(line.bounds, geometry: geometry)
                guard hasInk(in: box, width: raster.rgb.width, height: raster.rgb.height, bytes: bytes),
                    let location = normalizedBox(box, width: raster.rgb.width, height: raster.rgb.height)
                else { return nil }
                result.append(DocumentPDFTextBlock(text: line.text, location: location))
            }
            // Keep selection and the independently enforced transport bounds in agreement.
            guard (try? DocumentPDFTextBlock.parse(result)) != nil else { return nil }
            return result
        }
    }

    private func canvasBounds(_ source: CGRect, geometry: DocumentPageGeometry) -> CGRect {
        let x = source.minX - crop.minX
        let y = source.minY - crop.minY
        let w = source.width
        let h = source.height
        let display: CGRect
        switch rotation {
        case 90: display = CGRect(x: y, y: x, width: h, height: w)
        case 180: display = CGRect(x: crop.width - x - w, y: y, width: w, height: h)
        case 270: display = CGRect(x: crop.height - y - h, y: crop.width - x - w, width: h, height: w)
        default: display = CGRect(x: x, y: crop.height - y - h, width: w, height: h)
        }
        return CGRect(
            x: geometry.contentLeft + display.minX * geometry.scale,
            y: geometry.contentTop + display.minY * geometry.scale,
            width: display.width * geometry.scale, height: display.height * geometry.scale)
    }

    private func normalizedBox(_ box: CGRect, width: Int, height: Int) -> DoclingBoundingBox? {
        let units = Double(DoclingBoundingBox.denominator)
        return try? DoclingBoundingBox(
            left: max(0, Int(floor(box.minX * units / Double(width)))),
            top: max(0, Int(floor(box.minY * units / Double(height)))),
            right: min(DoclingBoundingBox.denominator, Int(ceil(box.maxX * units / Double(width)))),
            bottom: min(DoclingBoundingBox.denominator, Int(ceil(box.maxY * units / Double(height)))))
    }

    private func hasInk(
        in box: CGRect, width: Int, height: Int, bytes: UnsafeRawBufferPointer
    ) -> Bool {
        let left = max(0, Int(floor(box.minX)))
        let right = min(width, Int(ceil(box.maxX)))
        let top = max(0, Int(floor(box.minY)))
        let bottom = min(height, Int(ceil(box.maxY)))
        guard right > left, bottom > top else { return false }
        let vertical = bottom - top > right - left
        let start = vertical ? top : left
        let end = vertical ? bottom : right
        let segments = min(12, max(1, (end - start) / 18))
        var contrast = 0
        for segment in 0..<segments {
            let near = start + (end - start) * segment / segments
            let far = start + (end - start) * (segment + 1) / segments
            let xRange = vertical ? left..<right : near..<far
            let yRange = vertical ? near..<far : top..<bottom
            let stepX = max(1, xRange.count / 42)
            let stepY = max(1, yRange.count / 42)
            let anchor = (yRange.lowerBound * width + xRange.lowerBound) * 3
            scan: for y in stride(from: yRange.lowerBound, to: yRange.upperBound, by: stepY) {
                for x in stride(from: xRange.lowerBound, to: xRange.upperBound, by: stepX) {
                    let offset = (y * width + x) * 3
                    if abs(Int(bytes[offset]) - Int(bytes[anchor])) >= 20
                        || abs(Int(bytes[offset + 1]) - Int(bytes[anchor + 1])) >= 20
                        || abs(Int(bytes[offset + 2]) - Int(bytes[anchor + 2])) >= 20
                    {
                        contrast += 1
                        break scan
                    }
                }
            }
        }
        return contrast * 3 >= segments * 2
    }
}
