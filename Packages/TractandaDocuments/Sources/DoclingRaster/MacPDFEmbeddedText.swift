#if !os(Linux)
    import CoreGraphics
    import Foundation
    import PDFKit
    import TractandaClient

    /// Inspect graphics operators before trusting PDFKit's selectable text. PDFKit
    /// includes searchable overlays even when their PDF text rendering mode is invisible.
    private final class PDFPagePaint {
        private struct State {
            var transform = CGAffineTransform.identity
            var mode = 0
            var fillAlpha = CGFloat(1)
            var strokeAlpha = CGFloat(1)
        }

        private let crop: CGRect
        private var state = State()
        private var stack: [State] = []
        private var operations = 0
        private var imageArea = CGFloat(0)
        private var paths = 0
        private struct Rule {
            let fixed: CGFloat
            let lower: CGFloat
            let upper: CGFloat
        }
        private var horizontalRules: [Rule] = []
        private var verticalRules: [Rule] = []
        private var pathSegments: [(CGPoint, CGPoint)] = []
        private var pathStart: CGPoint?
        private var pathPoint: CGPoint?
        private let ruleTolerance: CGFloat = 0.5
        private var textShown = false
        private var invisibleText = false
        private var uncertainGraphics = false

        init(crop: CGRect) { self.crop = crop }

        func inspect(_ page: CGPDFPage) -> PDFEmbeddedTextSelection? {
            guard let table = CGPDFOperatorTableCreate() else { return .unavailable }
            defer { CGPDFOperatorTableRelease(table) }
            CGPDFOperatorTableSetCallback(table, "q") { scanner, info in
                PDFPagePaint.current(info).save(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "Q") { scanner, info in
                PDFPagePaint.current(info).restore(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
                PDFPagePaint.current(info).concatenate(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "Tr") { scanner, info in
                PDFPagePaint.current(info).setMode(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in
                PDFPagePaint.current(info).setGraphicsState(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
                PDFPagePaint.current(info).drawObject(scanner)
            }
            for name in ["Tj", "TJ", "'", "\""] {
                CGPDFOperatorTableSetCallback(table, name) { scanner, info in
                    PDFPagePaint.current(info).showText(scanner)
                }
            }
            CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
                PDFPagePaint.current(info).movePath(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
                PDFPagePaint.current(info).linePath(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "h") { _, info in
                PDFPagePaint.current(info).closePath()
            }
            CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
                PDFPagePaint.current(info).rectanglePath(scanner)
            }
            for name in ["c", "v", "y"] {
                CGPDFOperatorTableSetCallback(table, name) { scanner, info in
                    PDFPagePaint.current(info).curvePath(scanner)
                }
            }
            CGPDFOperatorTableSetCallback(table, "n") { _, info in
                PDFPagePaint.current(info).clearPath()
            }
            for name in ["B", "B*", "f", "F", "f*", "S"] {
                CGPDFOperatorTableSetCallback(table, name) { scanner, info in
                    PDFPagePaint.current(info).paintPath(scanner)
                }
            }
            for name in ["b", "b*", "s"] {
                CGPDFOperatorTableSetCallback(table, name) { scanner, info in
                    let paint = PDFPagePaint.current(info)
                    paint.closePath()
                    paint.paintPath(scanner)
                }
            }
            // Quartz delivers the complete inline image as an EI stream operand.
            CGPDFOperatorTableSetCallback(table, "EI") { scanner, info in
                PDFPagePaint.current(info).drawInlineImage(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "sh") { scanner, info in
                PDFPagePaint.current(info).rejectComplexGraphics(scanner)
            }
            let stream = CGPDFContentStreamCreateWithPage(page)
            defer { CGPDFContentStreamRelease(stream) }
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
            defer { CGPDFScannerRelease(scanner) }
            let completed = CGPDFScannerScan(scanner)
            if invisibleText { return .invisible }
            if uncertainGraphics || paths > 64 { return .mixed }
            guard completed else { return .unavailable }
            if !textShown { return imageArea > 0 ? .imageOnly : .empty }
            if imageArea >= 0.12 { return .mixed }
            return nil
        }

        private static func current(_ info: UnsafeMutableRawPointer?) -> PDFPagePaint {
            Unmanaged<PDFPagePaint>.fromOpaque(info!).takeUnretainedValue()
        }

        private func track(_ scanner: CGPDFScannerRef) {
            operations += 1
            if operations > 150_000 || stack.count > 256 {
                rejectComplexGraphics(scanner)
            }
        }

        private func save(_ scanner: CGPDFScannerRef) {
            track(scanner)
            stack.append(state)
        }

        private func restore(_ scanner: CGPDFScannerRef) {
            track(scanner)
            if let last = stack.popLast() { state = last } else { uncertainGraphics = true }
        }

        private func concatenate(_ scanner: CGPDFScannerRef) {
            track(scanner)
            var a: CGFloat = 0
            var b: CGFloat = 0
            var c: CGFloat = 0
            var d: CGFloat = 0
            var tx: CGFloat = 0
            var ty: CGFloat = 0
            guard CGPDFScannerPopNumber(scanner, &ty), CGPDFScannerPopNumber(scanner, &tx),
                CGPDFScannerPopNumber(scanner, &d), CGPDFScannerPopNumber(scanner, &c),
                CGPDFScannerPopNumber(scanner, &b), CGPDFScannerPopNumber(scanner, &a),
                [a, b, c, d, tx, ty].allSatisfy(\.isFinite)
            else {
                uncertainGraphics = true
                return
            }
            state.transform = CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
                .concatenating(state.transform)
        }

        private func setMode(_ scanner: CGPDFScannerRef) {
            track(scanner)
            var mode: CGPDFInteger = 0
            guard CGPDFScannerPopInteger(scanner, &mode), (0...7).contains(mode) else {
                uncertainGraphics = true
                return
            }
            state.mode = mode
        }

        private func setGraphicsState(_ scanner: CGPDFScannerRef) {
            track(scanner)
            var name: UnsafePointer<CChar>?
            var dictionary: CGPDFDictionaryRef?
            guard CGPDFScannerPopName(scanner, &name), let name,
                let object = CGPDFContentStreamGetResource(
                    CGPDFScannerGetContentStream(scanner), "ExtGState", name),
                CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary
            else {
                uncertainGraphics = true
                return
            }

            var alpha: CGFloat = 0
            if CGPDFDictionaryGetNumber(dictionary, "ca", &alpha) { state.fillAlpha = alpha }
            if CGPDFDictionaryGetNumber(dictionary, "CA", &alpha) { state.strokeAlpha = alpha }
            var mask: CGPDFObjectRef?
            var maskName: UnsafePointer<CChar>?
            if CGPDFDictionaryGetObject(dictionary, "SMask", &mask), let mask,
                !CGPDFObjectGetValue(mask, .name, &maskName)
                    || maskName.map({ String(cString: $0) }) != "None"
            {
                uncertainGraphics = true
            }
        }

        private func showText(_ scanner: CGPDFScannerRef) {
            track(scanner)
            textShown = true
            let fill = [0, 2, 4, 6].contains(state.mode) && state.fillAlpha > 0.05
            let stroke = [1, 2, 5, 6].contains(state.mode) && state.strokeAlpha > 0.05
            if !fill && !stroke { invisibleText = true }
        }

        private func drawObject(_ scanner: CGPDFScannerRef) {
            track(scanner)
            var name: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            var subtype: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name,
                let object = CGPDFContentStreamGetResource(
                    CGPDFScannerGetContentStream(scanner), "XObject", name),
                CGPDFObjectGetValue(object, .stream, &stream), let stream,
                let dictionary = CGPDFStreamGetDictionary(stream),
                CGPDFDictionaryGetName(dictionary, "Subtype", &subtype),
                let subtype, String(cString: subtype) == "Image"
            else {
                rejectComplexGraphics(scanner)
                return
            }

            recordImageArea()
        }

        private func drawInlineImage(_ scanner: CGPDFScannerRef) {
            track(scanner)
            var stream: CGPDFStreamRef?
            guard CGPDFScannerPopStream(scanner, &stream), stream != nil else {
                rejectComplexGraphics(scanner)
                return
            }
            recordImageArea()
        }

        private func recordImageArea() {
            let bounds = CGRect(x: 0, y: 0, width: 1, height: 1).applying(state.transform)
            guard !bounds.isInfinite, !bounds.isNull else {
                uncertainGraphics = true
                return
            }
            let overlap = crop.intersection(bounds)
            if !overlap.isNull {
                imageArea += overlap.width * overlap.height / (crop.width * crop.height)
            }
        }

        private func paintPath(_ scanner: CGPDFScannerRef) {
            track(scanner)
            paths += 1
            for (start, end) in pathSegments {
                if abs(start.y - end.y) <= ruleTolerance, (crop.minY...crop.maxY).contains(start.y) {
                    let lower = max(crop.minX, min(start.x, end.x))
                    let upper = min(crop.maxX, max(start.x, end.x))
                    if upper - lower >= max(10, crop.width * 0.03) {
                        horizontalRules.append(Rule(fixed: start.y, lower: lower, upper: upper))
                    }
                }
                if abs(start.x - end.x) <= ruleTolerance, (crop.minX...crop.maxX).contains(start.x) {
                    let lower = max(crop.minY, min(start.y, end.y))
                    let upper = min(crop.maxY, max(start.y, end.y))
                    if upper - lower >= max(10, crop.height * 0.03) {
                        verticalRules.append(Rule(fixed: start.x, lower: lower, upper: upper))
                    }
                }
            }
            clearPath()
            if horizontalRules.count + verticalRules.count > 256 {
                rejectComplexGraphics(scanner)
            }
            // A plain border has only corner contacts. A T junction or crossing
            // between long rules can change the reading order of aligned cells.
            if horizontalRules.contains(where: { horizontal in
                verticalRules.contains { vertical in
                    let x = vertical.fixed
                    let y = horizontal.fixed
                    let t = ruleTolerance
                    return x >= horizontal.lower - t && x <= horizontal.upper + t
                        && y >= vertical.lower - t && y <= vertical.upper + t
                        && ((x > horizontal.lower + t && x < horizontal.upper - t)
                            || (y > vertical.lower + t && y < vertical.upper - t))
                }
            }) {
                uncertainGraphics = true
            }
        }

        private func pathOperand(_ scanner: CGPDFScannerRef) -> CGPoint? {
            track(scanner)
            var x: CGFloat = 0
            var y: CGFloat = 0
            guard CGPDFScannerPopNumber(scanner, &y), CGPDFScannerPopNumber(scanner, &x),
                x.isFinite, y.isFinite
            else {
                uncertainGraphics = true
                return nil
            }
            return CGPoint(x: x, y: y).applying(state.transform)
        }

        private func movePath(_ scanner: CGPDFScannerRef) {
            pathPoint = pathOperand(scanner)
            pathStart = pathPoint
        }

        private func linePath(_ scanner: CGPDFScannerRef) {
            if let point = pathOperand(scanner) { appendLine(to: point) }
        }

        private func curvePath(_ scanner: CGPDFScannerRef) {
            pathPoint = pathOperand(scanner)
        }

        private func closePath() {
            if let pathStart { appendLine(to: pathStart) }
        }

        private func rectanglePath(_ scanner: CGPDFScannerRef) {
            track(scanner)
            var x: CGFloat = 0
            var y: CGFloat = 0
            var width: CGFloat = 0
            var height: CGFloat = 0
            guard CGPDFScannerPopNumber(scanner, &height), CGPDFScannerPopNumber(scanner, &width),
                CGPDFScannerPopNumber(scanner, &y), CGPDFScannerPopNumber(scanner, &x),
                [x, y, width, height].allSatisfy(\.isFinite)
            else {
                uncertainGraphics = true
                return
            }
            let first = CGPoint(x: x, y: y).applying(state.transform)
            pathStart = first
            pathPoint = first
            for point in [
                CGPoint(x: x + width, y: y), CGPoint(x: x + width, y: y + height),
                CGPoint(x: x, y: y + height),
            ] {
                appendLine(to: point.applying(state.transform))
            }
            closePath()
        }

        private func appendLine(to point: CGPoint) {
            if let start = pathPoint {
                if pathSegments.count < 256 {
                    pathSegments.append((start, point))
                } else {
                    uncertainGraphics = true
                }
            }
            pathPoint = point
        }

        private func clearPath() {
            pathSegments.removeAll(keepingCapacity: true)
            pathStart = nil
            pathPoint = nil
        }

        private func rejectComplexGraphics(_ scanner: CGPDFScannerRef) {
            uncertainGraphics = true
            CGPDFScannerStop(scanner)
        }
    }

    func macPDFEmbeddedText(
        page: CGPDFPage, selectablePage: () -> PDFPage?
    ) -> PDFEmbeddedTextSelection {
        let crop = page.getBoxRect(.cropBox)
        let rotation = Int(page.rotationAngle)
        guard crop.width.isFinite, crop.height.isFinite, crop.minX.isFinite, crop.minY.isFinite,
            crop.width > 0, crop.height > 0, page.getBoxRect(.mediaBox).contains(crop),
            [0, 90, 180, 270].contains(rotation)
        else { return .unmappable }
        if let result = PDFPagePaint(crop: crop).inspect(page) { return result }
        guard let textPage = selectablePage() else { return .unavailable }
        let count = textPage.numberOfCharacters
        guard count > 0 else { return .unmappable }
        guard count <= PDFEmbeddedTextPage.maximumCharacters,
            let selection = textPage.selection(for: NSRange(location: 0, length: count)),
            let selectedText = selection.string
        else { return .unmappable }
        let parts = selection.selectionsByLine()
        guard parts.count <= DoclingParsedPage.maximumBlocks else { return .unmappable }
        let lines = parts.compactMap { part in
            part.string.map { PDFSourceTextLine(text: $0, bounds: part.bounds(for: textPage)) }
        }
        let normalize: (String) -> [String.SubSequence] = { $0.split(whereSeparator: \.isWhitespace) }
        guard normalize(selectedText) == normalize(lines.map(\.text).joined(separator: "\n"))
        else { return .unmappable }
        return PDFEmbeddedTextPage.select(lines: lines, crop: crop, rotation: rotation)
    }
#endif
