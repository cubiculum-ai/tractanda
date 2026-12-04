import Foundation

/// Parses the deliberately small, non-executable DocTags subset used by document output.
public enum DoclingDocTagsParser {
    public enum Profile: Sendable {
        case legacy
        case codeBlocks
    }

    private static let maximumRawBytes = DoclingParsedPage.maximumRawBytes
    private static let maximumTextBytes = DoclingParsedPage.maximumTextBytes
    private static let maximumBlocks = DoclingParsedPage.maximumBlocks
    private static let maximumGridDimension = 32

    // The Docling DocumentToken code-language vocabulary, before adding < and >.
    // https://github.com/docling-project/docling-core/blob/main/docling_core/types/doc/tokens.py
    private static let codeLanguageMarkers: Set<String> = Set(
        [
            "Ada", "Awk", "Bash", "bc", "C", "C#", "C++", "CMake", "COBOL", "CSS", "Ceylon",
            "Clojure", "Crystal", "Cuda", "Cython", "D", "Dart", "dc", "Dockerfile", "Elixir",
            "Erlang", "FORTRAN", "Forth", "Go", "HTML", "Haskell", "Haxe", "Java", "JavaScript",
            "Julia", "Kotlin", "Lisp", "Lua", "Matlab", "MoonScript", "Nim", "OCaml", "ObjectiveC",
            "Octave", "PHP", "Pascal", "Perl", "Prolog", "Python", "Racket", "Ruby", "Rust", "SML",
            "SQL", "Scala", "Scheme", "Swift", "TypeScript", "unknown", "VisualBasic", "XML", "YAML",
        ].map { "_\($0)_" })

    private struct Marker {
        let name: String
        let closing: Bool
    }

    private struct Cursor {
        let source: String
        var index: String.Index

        init(_ source: String) {
            self.source = source
            self.index = source.startIndex
        }

        var isAtEnd: Bool { index == source.endIndex }

        var startsLiteralCodeLessThan: Bool {
            guard !isAtEnd, source[index] == "<" else { return false }
            let start = source.index(after: index)
            guard start < source.endIndex else { return false }
            let next = source[start]
            if next.isWhitespace || next == "=" || next == "<" { return true }
            guard next.isASCII else { return false }
            if !next.isNumber {
                guard next.isLetter, index > source.startIndex else { return false }
                let left = source[source.index(before: index)]
                guard left.isLetter || left.isNumber || "_)]".contains(left) else { return false }
            }

            // Comparisons may be compact (i<10, x<limit). A complete marker-shaped
            // sequence such as <text> or <2> still goes through structural validation.
            let end = source[start...].firstIndex { character in
                !(character.isASCII && (character.isLetter || character.isNumber || character == "_"))
            }
            return end.map { source[$0] != ">" } ?? true
        }

        mutating func readMarker(allowCodeLanguage: Bool = false) throws -> Marker? {
            guard index < source.endIndex, source[index] == "<" else { return nil }
            let start = source.index(after: index)
            guard let end = source[start...].firstIndex(of: ">") else {
                throw failure("Truncated DocTags marker.")
            }
            let body = source[start..<end]
            guard !body.isEmpty, body.utf8.count <= 64 else {
                throw failure("Empty or overlong DocTags marker.")
            }
            let isClosing = body.first == "/"
            let name = isClosing ? String(body.dropFirst()) : String(body)
            guard !name.isEmpty,
                name.utf8.allSatisfy({
                    (48...57).contains($0) || (65...90).contains($0)
                        || (97...122).contains($0) || $0 == 95
                }) || (allowCodeLanguage && !isClosing && (name == "_C#_" || name == "_C++_"))
            else {
                throw failure("Unsupported DocTags marker syntax.")
            }
            index = source.index(after: end)
            return Marker(name: name, closing: isClosing)
        }

        mutating func takeText(allowCodeComparisons: Bool = false, untilMarker predicate: (Marker) -> Bool)
            throws
            -> String
        {
            let start = index
            while index < source.endIndex {
                guard source[index] == "<", !(allowCodeComparisons && startsLiteralCodeLessThan) else {
                    index = source.index(after: index)
                    continue
                }
                let saved = index
                guard let marker = try readMarker() else { break }
                index = saved
                if predicate(marker) { break }
                throw failure("Nested or unsupported structure inside a DocTags block.")
            }
            return String(source[start..<index])
        }

        /// Position at the next sibling. An unterminated element consumes the remainder of
        /// this root: nested markup inside discarded content can never become searchable text.
        mutating func skipElement(named name: String) throws {
            let opening = "<" + name + ">"
            let closing = "</" + name + ">"
            var nesting = 1
            while let next = source[index...].firstIndex(of: "<") {
                index = next
                let tail = source[next...]
                if tail.hasPrefix("</doctag>") { return }
                if tail.hasPrefix("<doctag>") { throw failure("Nested doctag root.") }
                if tail.hasPrefix(closing) {
                    index = source.index(next, offsetBy: closing.count)
                    nesting -= 1
                    if nesting == 0 { return }
                } else if tail.hasPrefix(opening) {
                    nesting += 1
                    index = source.index(next, offsetBy: opening.count)
                } else {
                    index = source.index(after: next)
                }
            }
            throw failure("Truncated doctag root.")
        }

        func failure(_ message: String) -> TractandaError {
            TractandaError("unsupportedDocumentOutput", message)
        }
    }

    /// Parses one page that has already been decoded as UTF-8 text.
    public static func parse(_ raw: String, profile: Profile = .codeBlocks) throws -> DoclingParsedPage {
        try parse(raw, profile: profile, observeBlock: nil, observeLocation: nil)
    }

    /// Reconstructs only complete, strictly validated top-level blocks. The full raw
    /// transcript is retained so peers and rebuilds can reproduce this partial projection.
    public static func parseReadableBlocks(_ raw: String) throws -> DoclingParsedPage {
        var skipped = false
        let result = try parse(
            raw, profile: .codeBlocks, observeBlock: nil, observeLocation: nil, onSkipped: { skipped = true })
        guard skipped, !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TractandaError("unsupportedDocumentOutput", "No partial text projection is available.")
        }
        return result
    }

    /// Returns byte-preserving boundaries for complete top-level blocks.
    public static func parseWithBlockRanges(
        _ raw: String
    ) throws -> (page: DoclingParsedPage, ranges: [Range<String.Index>]) {
        var ranges: [Range<String.Index>] = []
        let page = try parse(
            raw, profile: .codeBlocks, observeBlock: { _, range in ranges.append(range) },
            observeLocation: nil)
        return (page, ranges)
    }

    /// Complete blocks observed before a length-limited result stopped.
    /// Callers may use them as evidence, but the prefix is never itself a page.
    public static func inspectPrefix(_ raw: String) -> (blocks: [DoclingBlock], boxes: [DoclingBoundingBox?])
    {
        var blocks: [DoclingBlock] = []
        var boxes: [DoclingBoundingBox?] = []
        _ = try? parse(
            raw, profile: .codeBlocks, observeBlock: { block, _ in blocks.append(block) },
            observeLocation: { boxes.append($0) })
        return (blocks, boxes)
    }

    private static func parse(
        _ raw: String, profile: Profile,
        observeBlock: ((DoclingBlock, Range<String.Index>) -> Void)?,
        observeLocation: ((DoclingBoundingBox?) -> Void)?, onSkipped: (() -> Void)? = nil
    ) throws -> DoclingParsedPage {
        let rawBytes = raw.utf8.count
        guard rawBytes <= maximumRawBytes else {
            throw TractandaError("resourceLimit", "DocTags page exceeds its raw byte limit.")
        }

        var cursor = Cursor(raw)
        while cursor.index < raw.endIndex, raw[cursor.index].isWhitespace {
            cursor.index = raw.index(after: cursor.index)
        }
        // A BOM is valid Unicode but not part of the declared DocTags wire grammar.
        guard cursor.index < raw.endIndex, raw[cursor.index] == "<",
            try cursor.readMarker().map({ $0.name == "doctag" && !$0.closing }) == true
        else { throw cursor.failure("Expected exactly one complete doctag root.") }

        var blocks: [DoclingBlock] = []
        var pageText = ""
        var visitedBlocks = 0
        while true {
            if cursor.isAtEnd { throw cursor.failure("Truncated doctag root.") }
            if raw[cursor.index] == "<" {
                let blockStart = cursor.index
                guard let marker = try cursor.readMarker() else {
                    throw cursor.failure("Invalid DocTags marker.")
                }
                if marker.name == "doctag", marker.closing {
                    break
                }
                guard !marker.closing else { throw cursor.failure("Unexpected closing marker.") }
                guard visitedBlocks < maximumBlocks else {
                    throw TractandaError("resourceLimit", "DocTags page exceeds its block limit.")
                }
                visitedBlocks += 1
                let bodyStart = cursor.index
                let block: ParsedBlock
                do {
                    block = try parseBlock(
                        marker.name, profile: profile, cursor: &cursor, observeLocation: observeLocation)
                } catch let error as TractandaError {
                    // Only failures inside this block can be isolated. Page byte, text and
                    // block-count limits are enforced outside this scope for every profile.
                    guard let onSkipped, marker.name != "doctag",
                        error.code == "unsupportedDocumentOutput" || error.code == "invalidDocumentOutput"
                            || (marker.name == "otsl" && error.code == "resourceLimit")
                    else { throw error }
                    cursor.index = bodyStart
                    try cursor.skipElement(named: marker.name)
                    onSkipped()
                    continue
                }
                let addition = block.text.utf8.count + (blocks.isEmpty ? 0 : 1)
                guard pageText.utf8.count <= maximumTextBytes - addition else {
                    throw TractandaError("resourceLimit", "DocTags page exceeds its plain-text limit.")
                }
                let start = pageText.utf8.count + (blocks.isEmpty ? 0 : 1)
                if !blocks.isEmpty { pageText.append("\n") }
                pageText.append(block.text)
                let finalized = try DoclingBlock(
                    kind: block.kind, headingLevel: block.headingLevel, location: block.location,
                    text: block.text, table: block.table, textByteStart: start,
                    textByteEnd: start + block.text.utf8.count)
                blocks.append(finalized)
                observeBlock?(finalized, blockStart..<cursor.index)
            } else {
                let start = cursor.index
                while cursor.index < raw.endIndex, raw[cursor.index] != "<" {
                    cursor.index = raw.index(after: cursor.index)
                }
                guard raw[start..<cursor.index].allSatisfy({ $0.isWhitespace }) else {
                    throw cursor.failure("Unexpected text between DocTags blocks.")
                }
            }
        }

        while cursor.index < raw.endIndex {
            guard raw[cursor.index].isWhitespace else {
                throw cursor.failure("Unexpected content after doctag root.")
            }
            cursor.index = raw.index(after: cursor.index)
        }
        return try DoclingParsedPage(rawDocTags: raw, blocks: blocks, text: pageText)
    }

    /// Strict UTF-8 admission; invalid byte sequences are rejected without replacement decoding.
    public static func parse(_ data: Data, profile: Profile = .codeBlocks) throws -> DoclingParsedPage {
        guard data.count <= maximumRawBytes else {
            throw TractandaError("resourceLimit", "DocTags page exceeds its raw byte limit.")
        }
        let raw = String(decoding: data, as: UTF8.self)
        guard Data(raw.utf8) == data else {
            throw TractandaError("invalidDocumentOutput", "DocTags page is not valid UTF-8.")
        }
        return try parse(raw, profile: profile)
    }

    private struct ParsedBlock {
        let kind: DoclingBlockKind
        let headingLevel: Int?
        let location: DoclingBoundingBox?
        let text: String
        let table: [[DoclingTableCell]]?
    }

    private static func parseBlock(
        _ name: String, profile: Profile, cursor: inout Cursor,
        observeLocation: ((DoclingBoundingBox?) -> Void)?
    ) throws
        -> ParsedBlock
    {
        let kind: DoclingBlockKind
        let headingLevel: Int?
        if name.hasPrefix("section_header_level_") {
            let suffix = name.dropFirst("section_header_level_".count)
            guard let level = Int(suffix), (0...5).contains(level), String(level) == suffix else {
                throw cursor.failure("Unsupported section header level.")
            }
            kind = .sectionHeader
            headingLevel = level
        } else if let supported = DoclingBlockKind(rawValue: name), supported != .table,
            supported != .code || profile == .codeBlocks
        {
            kind = supported
            headingLevel = nil
        } else if name == "otsl" {
            kind = .table
            headingLevel = nil
        } else {
            throw cursor.failure("Unsupported DocTags block tag <\(name)>.")
        }

        var locationValues: [Int] = []
        let maximumLocation = DoclingBoundingBox.denominator - (profile == .legacy ? 1 : 0)
        while true {
            let saved = cursor.index
            if kind == .code, cursor.startsLiteralCodeLessThan { break }
            guard let next = try cursor.readMarker(allowCodeLanguage: kind == .code) else { break }
            if !next.closing, next.name.hasPrefix("loc_") {
                guard locationValues.count < 4,
                    let value = Int(next.name.dropFirst(4)),
                    String(value) == next.name.dropFirst(4),
                    (0...maximumLocation).contains(value)
                else { throw cursor.failure("Malformed or out-of-range location token.") }
                locationValues.append(value)
            } else {
                if kind != .code || next.closing || !codeLanguageMarkers.contains(next.name) {
                    cursor.index = saved
                }
                break
            }
        }
        guard locationValues.isEmpty || locationValues.count == 4 else {
            throw cursor.failure("A location must contain exactly four leading loc tokens.")
        }
        let location: DoclingBoundingBox?
        if locationValues.isEmpty {
            location = nil
        } else {
            location = try DoclingBoundingBox(
                left: locationValues[0], top: locationValues[1],
                right: locationValues[2], bottom: locationValues[3])
        }
        observeLocation?(location)

        if kind == .table {
            let parsed = try parseTable(cursor: &cursor)
            return ParsedBlock(
                kind: kind, headingLevel: nil, location: location,
                text: parsed.text, table: parsed.cells)
        }

        // Code payloads are literal. Tag-shaped sequences such as <text> remain ambiguous
        // on the wire and are rejected by the same structural checks as other flat blocks.
        let content = try cursor.takeText(allowCodeComparisons: kind == .code) { $0.closing }
        guard let close = try cursor.readMarker(), close.closing, close.name == name else {
            throw cursor.failure("Mismatched or missing DocTags closing marker for <\(name)>.")
        }
        return ParsedBlock(
            kind: kind, headingLevel: headingLevel, location: location,
            text: content, table: nil)
    }

    private static func parseTable(cursor: inout Cursor) throws -> (cells: [[DoclingTableCell]], text: String)
    {
        var rows: [[DoclingTableCell]] = []
        var row: [DoclingTableCell] = []
        while true {
            guard let marker = try cursor.readMarker() else {
                throw cursor.failure("Truncated OTSL table.")
            }
            if marker.closing {
                guard marker.name == "otsl" else {
                    throw cursor.failure("Mismatched OTSL closing marker.")
                }
                if !row.isEmpty {
                    if let columns = rows.first?.count, row.count != columns {
                        throw cursor.failure("Ragged OTSL table grid.")
                    }
                    rows.append(row)
                }
                break
            }
            if marker.name == "nl" {
                guard !row.isEmpty else { throw cursor.failure("Empty OTSL row.") }
                if let columns = rows.first?.count, row.count != columns {
                    throw cursor.failure("Ragged OTSL table grid.")
                }
                rows.append(row)
                guard rows.count <= maximumGridDimension else {
                    throw TractandaError("resourceLimit", "OTSL table exceeds its row limit.")
                }
                row = []
                continue
            }
            guard marker.name != "corn", let cellKind = DoclingTableCellKind(rawValue: marker.name) else {
                if ["lcel", "ucel", "xcel"].contains(marker.name) {
                    throw cursor.failure("Merged OTSL spans are unsupported.")
                }
                throw cursor.failure("Unsupported OTSL marker <\(marker.name)>.")
            }
            guard row.count < maximumGridDimension else {
                throw TractandaError("resourceLimit", "OTSL table exceeds its column limit.")
            }
            let value: String
            if cellKind == .empty {
                value = ""
            } else {
                value = try cursor.takeText { marker in
                    marker.closing || marker.name == "nl"
                        || DoclingTableCellKind(rawValue: marker.name) != nil
                        || ["lcel", "ucel", "xcel"].contains(marker.name)
                }
            }
            row.append(try DoclingTableCell(kind: cellKind, text: value))
        }

        guard !rows.isEmpty, rows.count <= maximumGridDimension,
            let columns = rows.first?.count, (1...maximumGridDimension).contains(columns),
            rows.allSatisfy({ $0.count == columns })
        else { throw cursor.failure("OTSL table must be a nonempty rectangular grid.") }
        let text = rows.map { $0.map(\.text).joined(separator: "\t") }.joined(separator: "\n")
        return (rows, text)
    }
}
