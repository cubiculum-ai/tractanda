import DoclingRGB
import Foundation
import TractandaClient

/// A fallback partitions only the existing page crop. Both sides see the same
/// whitespace at each seam, while every ink-bearing row belongs to one side.
package enum DoclingPageRegions {
    package struct Region: Equatable {
        package let rows: Range<Int>
        package let ownership: Range<Int>

        package func crop(_ page: PackedRGB8) throws -> PackedRGB8 {
            let stride = page.width * 3
            let first = page.bytes.startIndex
            return try PackedRGB8(
                width: page.width, height: rows.count,
                bytes: page.bytes.subdata(
                    in: first + rows.lowerBound * stride..<first + rows.upperBound * stride))
        }
    }

    package struct RecoveredRegion {
        package let region: Region
        package let rawDocTags: String

        package init(region: Region, rawDocTags: String) {
            self.region = region
            self.rawDocTags = rawDocTags
        }
    }

    package struct Attempt {
        package let rawDocTags: String
        package let generatedTokens: Int
        package let stoppedNormally: Bool
        package let lengthLimited: Bool

        package init(rawDocTags: String, generatedTokens: Int, stoppedNormally: Bool, lengthLimited: Bool) {
            self.rawDocTags = rawDocTags
            self.generatedTokens = generatedTokens
            self.stoppedNormally = stoppedNormally
            self.lengthLimited = lengthLimited
        }
    }

    package struct RecoveredPage {
        package let rawDocTags: String
        package let breaks: [Int]
        package let generatedTokens: Int
    }

    package static func recover(
        _ page: PackedRGB8, wholePageRaw: String, isolation: isolated (any Actor)? = #isolation,
        convert: (Region) async throws -> Attempt
    ) async throws -> RecoveredPage? {
        guard !hasUnsupportedSpans(wholePageRaw) else { return nil }
        let prefix = DoclingDocTagsParser.inspectPrefix(wholePageRaw)
        guard !prefix.boxes.isEmpty,
            var regions = split(wholePage(height: page.height), page: page, prefixBoxes: [prefix.boxes])
        else {
            return nil
        }
        var knownTables = prefix.blocks.compactMap { knownTable($0, region: nil, height: page.height) }
        var outputs: [Attempt] = []
        for region in regions { outputs.append(try await convert(region)) }

        // Preserve completed bands and all previously observed blocks while subdividing.
        var observedBoxes = [prefix.boxes]
        while let index = outputs.firstIndex(where: { !$0.stoppedNormally }) {
            guard regions.count < DocumentGenerationLimits.maximumRegions, outputs[index].lengthLimited,
                !hasUnsupportedSpans(outputs[index].rawDocTags)
            else { return nil }
            let region = regions[index]
            let regionPrefix = DoclingDocTagsParser.inspectPrefix(outputs[index].rawDocTags)
            let regionBoxes = try regionPrefix.boxes.map {
                try $0.map { try pageBox($0, in: region, height: page.height) }
            }
            observedBoxes.append(regionBoxes)
            guard !regionBoxes.isEmpty,
                let smaller = split(region, page: page, prefixBoxes: observedBoxes)
            else { return nil }
            knownTables += regionPrefix.blocks.compactMap {
                knownTable($0, region: region, height: page.height)
            }
            var retried: [Attempt] = []
            for region in smaller { retried.append(try await convert(region)) }
            regions.replaceSubrange(index...index, with: smaller)
            outputs.replaceSubrange(index...index, with: retried)
        }

        let recovered = zip(regions, outputs).map {
            RecoveredRegion(region: $0.0, rawDocTags: $0.1.rawDocTags)
        }
        let count = outputs.reduce(0) { $0 + $1.generatedTokens }
        guard (0..<DocumentGenerationLimits.maximumPageTokens).contains(count),
            let merged = try? merge(recovered, height: page.height, knownTables: knownTables)
        else { return nil }
        return RecoveredPage(rawDocTags: merged.rawDocTags, breaks: merged.breaks, generatedTokens: count)
    }

    package static func wholePage(height: Int) -> Region {
        Region(rows: 0..<height, ownership: 0..<height)
    }

    package static func split(
        _ region: Region, page: PackedRGB8, prefixBoxes: [[DoclingBoundingBox?]]
    ) -> [Region]? {
        let ownership = region.ownership
        // Search near the middle to avoid giving most of the page to a retry.
        let third = ownership.count / 3
        let search = (ownership.lowerBound + third)..<(ownership.upperBound - third)
        let minimumGap = max(12, page.height / 48)
        guard search.count >= minimumGap else { return nil }

        let gaps = page.bytes.withUnsafeBytes { bytes in
            let stride = page.width * 3
            var start: Int?
            var gaps: [Range<Int>] = []
            for row in search {
                // Uniform near-white rows. Ink, graphical rules and noisy seams
                // prevent a partition instead of being silently dropped.
                let isWhite = bytes[row * stride..<(row + 1) * stride].allSatisfy { $0 >= 245 }
                if isWhite, start == nil { start = row }
                if !isWhite, let first = start {
                    if row - first >= minimumGap { gaps.append(first..<row) }
                    start = nil
                }
            }
            if let start, search.upperBound - start >= minimumGap {
                gaps.append(start..<search.upperBound)
            }
            return gaps
        }
        let center = ownership.lowerBound + ownership.count / 2
        let ranked = gaps.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            let leftDistance = abs(lhs.lowerBound + lhs.count / 2 - center)
            let rightDistance = abs(rhs.lowerBound + rhs.count / 2 - center)
            return leftDistance == rightDistance
                ? lhs.lowerBound < rhs.lowerBound : leftDistance < rightDistance
        }
        for gap in ranked {
            let seam = gap.lowerBound + gap.count / 2
            guard prefixBoxes.allSatisfy({ compatible(seam: seam, height: page.height, with: $0) })
            else { continue }
            let overlap = gap.count / 4
            return [
                Region(
                    rows: region.rows.lowerBound..<seam + overlap,
                    ownership: ownership.lowerBound..<seam),
                Region(
                    rows: seam - overlap..<region.rows.upperBound,
                    ownership: seam..<ownership.upperBound),
            ]
        }
        return nil
    }

    private static func compatible(seam: Int, height: Int, with prefix: [DoclingBoundingBox?]) -> Bool {
        let seamPosition = seam * DoclingBoundingBox.denominator
        var sawBelow = false
        for location in prefix {
            guard let box = location else { return false }
            let above = box.bottom * height <= seamPosition
            let below = box.top * height >= seamPosition
            // A band must neither bisect a known block nor interleave the
            // full-page model's observed reading order (for example columns).
            if !above && !below || (above && sawBelow) { return false }
            if below { sawBelow = true }
        }
        return true
    }

    private struct KnownTable {
        let location: DoclingBoundingBox
        let cells: [[DoclingTableCell]]
    }

    private static func knownTable(_ block: DoclingBlock, region: Region?, height: Int) -> KnownTable? {
        guard let cells = block.table, let box = block.location else { return nil }
        if let region {
            guard let mapped = try? pageBox(box, in: region, height: height) else { return nil }
            return KnownTable(location: mapped, cells: cells)
        }
        return KnownTable(location: box, cells: cells)
    }

    private static func pageBox(_ box: DoclingBoundingBox, in region: Region, height: Int) throws
        -> DoclingBoundingBox
    {
        let origin = region.rows.lowerBound * DoclingBoundingBox.denominator
        let top = origin + box.top * region.rows.count
        let bottom = origin + box.bottom * region.rows.count
        return try DoclingBoundingBox(
            left: box.left, top: top / height, right: box.right, bottom: (bottom + height - 1) / height)
    }

    private static func hasUnsupportedSpans(_ raw: String) -> Bool {
        ["<lcel>", "<ucel>", "<xcel>"].contains { raw.contains($0) }
    }

    private static func merge(
        _ regions: [RecoveredRegion], height: Int, knownTables: [KnownTable]
    ) throws -> (rawDocTags: String, breaks: [Int])? {
        guard (2...DocumentGenerationLimits.maximumRegions).contains(regions.count),
            regions.first?.region.ownership.lowerBound == 0,
            regions.last?.region.ownership.upperBound == height
        else { return nil }
        var previousEnd = 0
        var raw = "<doctag>"
        let tableMargin = max(12, height / 32)
        let unit = DoclingBoundingBox.denominator
        for recovery in regions {
            let region = recovery.region
            guard region.ownership.lowerBound == previousEnd else { return nil }
            previousEnd = region.ownership.upperBound

            let parsed = try DoclingDocTagsParser.parseWithBlockRanges(recovery.rawDocTags)
            guard !parsed.page.blocks.isEmpty else { return nil }
            for (block, range) in zip(parsed.page.blocks, parsed.ranges) {
                guard let box = block.location, box.top < box.bottom, box.left < box.right else { return nil }
                let top = region.rows.lowerBound * unit + box.top * region.rows.count
                let bottom = region.rows.lowerBound * unit + box.bottom * region.rows.count
                let margin = block.kind == .table ? tableMargin : 0
                let lower = (region.ownership.lowerBound + margin) * unit
                let upper = (region.ownership.upperBound - margin) * unit
                // A possible crop-edge table is incomplete. In particular,
                // never combine close-looking rows into a table at a seam.
                if (region.ownership.lowerBound > 0 && top < lower)
                    || (region.ownership.upperBound < height && bottom > upper)
                {
                    return nil
                }
                let fragment = remap(
                    recovery.rawDocTags[range], from: box, to: try pageBox(box, in: region, height: height))
                guard fragment.utf8.count <= DoclingParsedPage.maximumRawBytes - raw.utf8.count - 9 else {
                    return nil
                }
                raw += fragment
            }
        }
        raw += "</doctag>"
        let combined = try DoclingDocTagsParser.parse(raw)
        // Do not turn a known table into text or give it a new grid after a retry.
        for table in knownTables {
            let known = table.location
            let matches = combined.blocks.filter { block in
                guard block.kind == .table, let box = block.location else { return false }
                return block.table == table.cells
                    && box.top < known.bottom && known.top < box.bottom
                    && box.left < known.right && known.left < box.right
            }
            guard matches.count == 1 else { return nil }
        }
        return (raw, regions.dropLast().map(\.region.ownership.upperBound))
    }

    private static func remap(_ raw: Substring, from box: DoclingBoundingBox, to mapped: DoclingBoundingBox)
        -> String
    {
        // The shared parser established that exactly four leading location
        // markers appear here. Leave the literal text, code and OTSL payload intact.
        let endOfOpening = raw.index(after: raw.firstIndex(of: ">")!)
        let oldLocation = loc(box.left, box.top, box.right, box.bottom)
        let payload = raw[endOfOpening...].dropFirst(oldLocation.count)
        return raw[..<endOfOpening] + loc(mapped.left, mapped.top, mapped.right, mapped.bottom) + payload
    }

    private static func loc(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) -> String {
        "<loc_\(left)><loc_\(top)><loc_\(right)><loc_\(bottom)>"
    }
}
