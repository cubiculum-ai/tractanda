import Foundation

enum DocLangNode: Sendable {
    case text(String)
    case element(DocLangElement)

    var isWhitespace: Bool {
        if case .text(let text) = self { return text.utf8.allSatisfy(DocLangSyntax.isSpace) }
        return false
    }
}

struct DocLangElement: Sendable {
    let name: String
    let attributes: [String: String]
    let children: [DocLangNode]
    let selfClosing: Bool

    // The model dialect uses one document namespace. Unknown or prefixed elements
    // are handled by the projection's vocabulary checks.
    var usesInheritedNamespace: Bool { attributes["xmlns"] == nil }
}

/// The Granite DocLang page dialect uses XML-shaped tokens and literal OCR text.
/// Read those locally so the accepted grammar has no entity, file, or network hooks.
struct DocLangSyntax {
    private static let maximumDepth = 32
    private static let maximumNodes = 32_768
    private static let maximumNameBytes = 64
    private static let maximumAttributes = 16

    private let bytes: [UInt8]
    private var offset = 0
    private var nodes = 0

    init(_ raw: String) throws {
        guard raw.utf8.count <= DoclingParsedPage.maximumRawBytes else {
            throw Self.limit("DocLang page exceeds its raw byte limit.")
        }
        guard raw.unicodeScalars.allSatisfy({ Self.isTextScalar($0.value) }) else {
            throw Self.invalid("DocLang contains an invalid text character.")
        }
        bytes = Array(raw.utf8)
    }

    mutating func readPage() throws -> DocLangElement {
        try skipTrivia()
        guard current == 60, startsMarkup else {
            throw Self.invalid("Expected one DocLang page element.")
        }
        let root = try readElement(depth: 0)
        try skipTrivia()
        guard root.name == "doclang", offset == bytes.count else {
            throw Self.invalid("Expected exactly one complete DocLang page element.")
        }
        return root
    }

    private mutating func readElement(depth: Int) throws -> DocLangElement {
        guard depth <= Self.maximumDepth else { throw Self.limit("DocLang nesting is too deep.") }
        try countNode()
        try require(60)
        let name = try readName()
        guard depth == 0 || name != "doclang" else { throw Self.invalid("Nested DocLang page.") }
        guard name != "page_break" else { throw Self.invalid("Expected single-page DocLang output.") }
        var attributes: [String: String] = [:]
        while true {
            let start = offset
            skipSpace()
            if consume(47) {
                try require(62)
                return DocLangElement(name: name, attributes: attributes, children: [], selfClosing: true)
            }
            if consume(62) { break }
            guard offset > start, attributes.count < Self.maximumAttributes else {
                throw Self.invalid("Invalid DocLang attributes.")
            }
            let key = try readName()
            skipSpace()
            try require(61)
            skipSpace()
            guard let quote = current, quote == 34 || quote == 39 else {
                throw Self.invalid("Expected a quoted DocLang attribute.")
            }
            offset += 1
            let startValue = offset
            while let byte = current, byte != quote {
                guard byte != 60 else { throw Self.invalid("Invalid DocLang attribute value.") }
                offset += 1
            }
            guard attributes[key] == nil else { throw Self.invalid("Duplicate DocLang attribute.") }
            attributes[key] = try Self.decodeText(bytes[startValue..<offset])
            try require(quote)
        }
        var children: [DocLangNode] = []
        while let byte = current {
            if byte == 60 {
                if hasPrefix("</") {
                    offset += 2
                    let closing = try readName()
                    skipSpace()
                    try require(62)
                    guard closing == name else { throw Self.invalid("Mismatched DocLang closing tag.") }
                    return DocLangElement(
                        name: name, attributes: attributes, children: children, selfClosing: false)
                }
                if hasPrefix("<!--") {
                    try skipComment()
                    continue
                }
                if hasPrefix("<![CDATA[") {
                    offset += 9
                    let start = offset
                    try scanUntil("]]>")
                    try countNode()
                    children.append(.text(String(decoding: bytes[start..<offset], as: UTF8.self)))
                    offset += 3
                    continue
                }
                if hasPrefix("<!") || hasPrefix("<?") {
                    throw Self.invalid("DocLang markup declarations are unsupported.")
                }
                if startsMarkup {
                    children.append(.element(try readElement(depth: depth + 1)))
                    continue
                }
            }
            let start = offset
            repeat { offset += 1 } while current != nil && (current != 60 || !startsMarkup)
            try countNode()
            children.append(.text(try Self.decodeText(bytes[start..<offset])))
        }
        throw Self.invalid("Truncated DocLang element.")
    }

    /// Bare comparisons such as `p < 0.05` and `x<limit` may appear in OCR text.
    /// A complete tag-shaped sequence is markup, including an unknown element.
    private var startsMarkup: Bool {
        guard current == 60, offset + 1 < bytes.count else { return false }
        var next = offset + 1
        let first = bytes[next]
        if first == 33 || first == 47 || first == 63 { return true }
        guard Self.isNameStart(first) else { return false }
        repeat { next += 1 } while next < bytes.count && Self.isNameByte(bytes[next])
        let endOfName = next
        while next < bytes.count && Self.isSpace(bytes[next]) { next += 1 }
        guard next < bytes.count else { return false }
        if bytes[next] == 62 || bytes[next] == 47 { return true }
        guard next > endOfName, Self.isNameStart(bytes[next]) else { return false }
        repeat { next += 1 } while next < bytes.count && Self.isNameByte(bytes[next])
        while next < bytes.count && Self.isSpace(bytes[next]) { next += 1 }
        return next < bytes.count && (bytes[next] == 61 || bytes[next] == 62 || bytes[next] == 47)
    }

    private mutating func readName() throws -> String {
        let start = offset
        guard let byte = current, Self.isNameStart(byte) else {
            throw Self.invalid("Invalid DocLang tag or attribute name.")
        }
        repeat { offset += 1 } while current.map(Self.isNameByte) == true
        guard offset - start <= Self.maximumNameBytes else {
            throw Self.limit("DocLang tag or attribute name is too long.")
        }
        return String(decoding: bytes[start..<offset], as: UTF8.self)
    }

    private mutating func skipTrivia() throws {
        skipSpace()
        while hasPrefix("<!--") {
            try skipComment()
            skipSpace()
        }
    }

    private mutating func skipComment() throws {
        offset += 4
        try scanUntil("--")
        offset += 2
        try require(62)
    }

    private mutating func scanUntil(_ marker: String) throws {
        let markerBytes = Array(marker.utf8)
        while current != nil {
            if bytes[offset...].starts(with: markerBytes) { return }
            offset += 1
        }
        throw Self.invalid("Truncated DocLang comment or character data.")
    }

    private var current: UInt8? { offset < bytes.count ? bytes[offset] : nil }

    private func hasPrefix(_ marker: String) -> Bool {
        bytes[offset...].starts(with: marker.utf8)
    }

    private mutating func skipSpace() {
        while current.map(Self.isSpace) == true { offset += 1 }
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard current == byte else { return false }
        offset += 1
        return true
    }

    private mutating func require(_ byte: UInt8) throws {
        guard consume(byte) else { throw Self.invalid("Malformed DocLang tag.") }
    }

    private mutating func countNode() throws {
        nodes += 1
        guard nodes <= Self.maximumNodes else { throw Self.limit("DocLang page has too many nodes.") }
    }

    static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...10).contains(byte) || byte == 13 }

    private static func isNameStart(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || byte == 95 || byte >= 128
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        isNameStart(byte) || (48...57).contains(byte) || byte == 45 || byte == 46 || byte == 58
    }

    private static func isTextScalar(_ value: UInt32) -> Bool {
        value == 9 || value == 10 || value == 13 || (32...0xD7FF).contains(value)
            || (0xE000...0xFFFD).contains(value) || (0x10000...0x10FFFF).contains(value)
    }

    /// Decode XML's predefined and numeric escapes once. Unrecognized ampersand
    /// sequences remain literal OCR text, including references to unknown names.
    private static func decodeText(_ bytes: ArraySlice<UInt8>) throws -> String {
        guard bytes.contains(38) else { return String(decoding: bytes, as: UTF8.self) }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = bytes.startIndex
        while index < bytes.endIndex {
            if bytes[index] == 38,
                let end = bytes[(index + 1)..<min(index + 13, bytes.endIndex)].firstIndex(of: 59),
                let scalar = try escapedScalar(bytes[(index + 1)..<end])
            {
                output.append(contentsOf: String(scalar).utf8)
                index = end + 1
            } else {
                output.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func escapedScalar(_ bytes: ArraySlice<UInt8>) throws -> Unicode.Scalar? {
        switch String(decoding: bytes, as: UTF8.self) {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default: break
        }
        guard bytes.first == 35 else { return nil }
        let hex = bytes.dropFirst().first == 120
        let digits = bytes.dropFirst(hex ? 2 : 1)
        guard !digits.isEmpty,
            digits.allSatisfy({
                (48...57).contains($0) || (hex && ((65...70).contains($0) || (97...102).contains($0)))
            })
        else { return nil }
        guard let value = UInt32(String(decoding: digits, as: UTF8.self), radix: hex ? 16 : 10),
            isTextScalar(value), let scalar = Unicode.Scalar(value)
        else { throw invalid("DocLang contains an invalid numeric character reference.") }
        return scalar
    }

    private static func invalid(_ message: String) -> TractandaError {
        TractandaError("invalidDocumentOutput", message)
    }

    private static func limit(_ message: String) -> TractandaError {
        TractandaError("resourceLimit", message)
    }
}
