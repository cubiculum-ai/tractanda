import Foundation

/// Searchable projection of one complete Granite Docling V2 DocLang transcript.
public struct DocLangProjection: Encodable, Equatable, Sendable {
    public let parsed: DoclingParsedPage
    /// At least one unsupported or malformed region was excluded from the text projection.
    /// A valid blank page or a picture without embedded text can be complete and empty.
    public let isPartial: Bool
}

/// Projects the single-page model dialect of DocLang 0.9 onto Tractanda's document blocks.
/// https://github.com/doclang-project/doclang/blob/v0.9.0/spec.md
public enum DocLangParser {
    public static func parse(_ raw: String) throws -> DocLangProjection {
        var syntax = try DocLangSyntax(raw)
        let root = try syntax.readPage()
        guard root.attributes.keys.allSatisfy({ $0 == "version" || $0 == "xmlns" }),
            root.attributes["version"].map({ $0 == "0.9" }) ?? true,
            root.attributes["xmlns"].map({ $0 == "https://www.doclang.ai/ns/v0" }) ?? true
        else { throw unsupported("Unsupported DocLang page dialect.") }

        var children = root.children.drop(while: \.isWhitespace)
        var resolution = Resolution.model
        var excludedMetadata = false
        if case .element(let head)? = children.first, head.name == "head", head.usesInheritedNamespace {
            resolution = try Resolution.read(head.children, excludedMetadata: &excludedMetadata)
            children = children.dropFirst()
        }
        var projector = Projector(resolution: resolution)
        projector.isPartial = excludedMetadata
        try projector.visit(children)
        let text = projector.blocks.map(\.text).joined(separator: "\n")
        if projector.isPartial && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw unsupported("DocLang page has no supported text projection.")
        }
        return DocLangProjection(
            parsed: try DoclingParsedPage(rawDocLang: raw, blocks: projector.blocks, text: text),
            isPartial: projector.isPartial)
    }

    private static let blockKinds: [String: DoclingBlockKind] = [
        "text": .text, "caption": .caption, "footnote": .footnote, "page_header": .pageHeader,
        "page_footer": .pageFooter, "code": .code, "formula": .text,
    ]
    private static let inlineFormatting: Set<String> = [
        "bold", "italic", "underline", "strikethrough", "superscript", "subscript", "handwriting", "rtl",
        "ltr",
        "code", "formula",
    ]
    private static let metadataNames: Set<String> = [
        "label", "thread", "xref", "href", "layer", "location", "caption", "description", "summary", "custom",
    ]
    private static let nestedBlocks: Set<String> = ["list", "group", "picture", "table"]

    struct ElementContent {
        let location: DoclingBoundingBox?
        let captions: [DocLangElement]
        let body: ArraySlice<DocLangNode>
    }

    struct Resolution {
        static let model = Resolution(width: 512, height: 512)
        let width: Int64
        let height: Int64

        static func read(_ children: [DocLangNode], excludedMetadata: inout Bool) throws -> Resolution {
            var resolution: Resolution?
            for case .element(let element) in children where element.name == "default_resolution" {
                guard element.usesInheritedNamespace else {
                    excludedMetadata = true
                    continue
                }
                guard resolution == nil, element.selfClosing,
                    element.attributes.keys.allSatisfy({ $0 == "width" || $0 == "height" })
                else { throw unsupported("Invalid DocLang default resolution.") }
                resolution = Resolution(
                    width: try axis(element.attributes["width"], default: model.width, minimum: 0),
                    height: try axis(element.attributes["height"], default: model.height, minimum: 0))
            }
            return resolution ?? model
        }

        static func axis(_ value: String?, default fallback: Int64, minimum: Int = 1) throws -> Int64 {
            guard let value else { return fallback }
            guard let axis = decimal(value), (minimum...Int(Int32.max)).contains(axis) else {
                throw unsupported("Invalid DocLang coordinate resolution.")
            }
            return Int64(axis)
        }
    }

    private struct Coordinate {
        let value: Int64
        let limit: Int64

        func isBeforeOrAt(_ other: Coordinate) -> Bool {
            // Both factors are bounded by Int32.max before comparing rational positions.
            value * other.limit <= other.value * limit
        }

        var quantized: Int {
            Int((value * Int64(DoclingBoundingBox.denominator) + limit / 2) / limit)
        }
    }

    /// Metadata is restricted to the leading sequence. Arbitrary suffix elements cannot supply geometry.
    static func content(
        _ children: ArraySlice<DocLangNode>, resolution: Resolution = .model
    ) throws -> ElementContent {
        var index = children.startIndex
        var bodyStart = index
        var coordinates: [Coordinate] = []
        var captions: [DocLangElement] = []
        while index < children.endIndex {
            let node = children[index]
            index += 1
            if node.isWhitespace { continue }
            guard case .element(let element) = node, metadataNames.contains(element.name) else { break }
            // Custom metadata is opaque, including any namespace and content it declares.
            guard element.name == "custom" || element.usesInheritedNamespace else {
                throw unsupported("Unsupported embedded DocLang namespace.")
            }
            if element.name != "location" && (1...3).contains(coordinates.count) {
                throw unsupported("Incomplete DocLang location box.")
            }
            if element.name == "caption" { captions.append(element) }
            if element.name == "location" {
                guard coordinates.count < 4, element.selfClosing,
                    let value = element.attributes["value"], let coordinate = decimal(value),
                    element.attributes.keys.allSatisfy({ $0 == "value" || $0 == "resolution" })
                else { throw unsupported("Invalid DocLang location token.") }
                let fallback = coordinates.count.isMultiple(of: 2) ? resolution.width : resolution.height
                let limit = try Resolution.axis(element.attributes["resolution"], default: fallback)
                guard Int64(coordinate) < limit else { throw unsupported("Invalid DocLang location token.") }
                coordinates.append(Coordinate(value: Int64(coordinate), limit: limit))
            }
            bodyStart = index
        }
        let box: DoclingBoundingBox?
        if coordinates.isEmpty {
            box = nil
        } else {
            guard coordinates.count == 4, coordinates[0].isBeforeOrAt(coordinates[2]),
                coordinates[1].isBeforeOrAt(coordinates[3])
            else {
                throw unsupported("Invalid DocLang location box.")
            }
            let quantized = coordinates.map(\.quantized)
            box = try DoclingBoundingBox(
                left: quantized[0], top: quantized[1], right: quantized[2], bottom: quantized[3])
        }
        return ElementContent(location: box, captions: captions, body: children[bodyStart...])
    }

    private static func decimal(_ value: String) -> Int? {
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(value)
    }

    static func unsupported(_ message: String) -> TractandaError {
        TractandaError("unsupportedDocumentOutput", message)
    }

    static func inlineText(_ children: [DocLangNode], resolution: Resolution = .model) throws -> String {
        try inlineText(children[...], resolution: resolution)
    }

    private static func inlineText(_ children: ArraySlice<DocLangNode>, resolution: Resolution) throws
        -> String
    {
        var plain = InlineText(resolution: resolution)
        try plain.append(children)
        return plain.text
    }

    /// Folds presentation whitespace across inline element boundaries. Code and math
    /// can carry exact interior whitespace through their explicit content element.
    private struct InlineText {
        let resolution: Resolution
        var text = ""
        var pendingSpace = false

        mutating func append(_ children: ArraySlice<DocLangNode>) throws {
            for node in children {
                switch node {
                case .text(let value):
                    for scalar in value.unicodeScalars {
                        if scalar.value <= 32 && DocLangSyntax.isSpace(UInt8(scalar.value)) {
                            pendingSpace = !text.isEmpty
                        } else {
                            flushSpace()
                            text.unicodeScalars.append(scalar)
                        }
                    }
                case .element(let element):
                    guard element.usesInheritedNamespace else {
                        throw unsupported("Unsupported embedded DocLang namespace.")
                    }
                    switch element.name {
                    case "content":
                        for literal in element.children {
                            guard case .text(let value) = literal else {
                                throw unsupported("Unsupported nested DocLang literal content.")
                            }
                            if !value.isEmpty {
                                flushSpace()
                                text += value
                            }
                        }
                    case "br" where element.selfClosing && element.attributes.isEmpty:
                        pendingSpace = false
                        text += "\n"
                    case "checkbox" where element.selfClosing:
                        switch element.attributes["class"] {
                        case "selected":
                            flushSpace()
                            text += "☑"
                        case "unselected", nil:
                            flushSpace()
                            text += "☐"
                        default:
                            throw unsupported("Unsupported DocLang checkbox state.")
                        }
                    case let name where inlineFormatting.contains(name):
                        let parts = try content(element.children[...], resolution: resolution)
                        guard parts.captions.isEmpty else {
                            throw unsupported("Unsupported DocLang inline caption.")
                        }
                        try append(parts.body)
                    default:
                        throw unsupported("Unsupported inline DocLang element.")
                    }
                }
            }
        }

        private mutating func flushSpace() {
            if pendingSpace { text += " " }
            pendingSpace = false
        }
    }

    private struct Projector {
        let resolution: Resolution
        var blocks: [DoclingBlock] = []
        var isPartial = false
        private var byteEnd = 0

        init(resolution: Resolution) { self.resolution = resolution }

        mutating func visit(_ children: ArraySlice<DocLangNode>, insidePicture: Bool = false) throws {
            for node in children {
                switch node {
                case .element(let element):
                    try visit(element, insidePicture: insidePicture)
                case .text:
                    if !node.isWhitespace { isPartial = true }
                }
            }
        }

        mutating func visit(_ element: DocLangElement, insidePicture: Bool = false) throws {
            do {
                guard element.usesInheritedNamespace else {
                    throw unsupported("Unsupported embedded DocLang namespace.")
                }
                switch element.name {
                case "group":
                    try visit(element.children[...])
                case "picture":
                    let parts = try content(element.children[...], resolution: resolution)
                    try visitCaptions(parts.captions)
                    try visit(parts.body, insidePicture: true)
                case "list":
                    try visitList(element)
                case "table":
                    let parts = try content(element.children[...], resolution: resolution)
                    try visitCaptions(parts.captions)
                    try appendTable(parts.body, location: parts.location)
                case "tabular" where insidePicture:
                    try appendTable(element.children[...], location: nil)
                case "src" where insidePicture && element.selfClosing:
                    return
                case "heading":
                    let headingLevel = element.attributes["level"].map { decimal($0) ?? 0 } ?? 1
                    guard (1...6).contains(headingLevel) else {
                        throw unsupported("Invalid DocLang heading level.")
                    }
                    let kind: DoclingBlockKind = headingLevel == 1 ? .title : .sectionHeader
                    try visitText(element, kind: kind, level: headingLevel == 1 ? nil : headingLevel - 1)
                default:
                    guard let kind = blockKinds[element.name] else {
                        throw unsupported("Unsupported DocLang page element.")
                    }
                    try visitText(element, kind: kind)
                }
            } catch let error as TractandaError where error.code == "unsupportedDocumentOutput" {
                isPartial = true
            }
        }

        private mutating func visitText(_ element: DocLangElement, kind: DoclingBlockKind, level: Int? = nil)
            throws
        {
            let parts = try content(element.children[...], resolution: resolution)
            try visitCaptions(parts.captions)
            if element.name == "text" {
                try visitMixedText(parts.body, kind: kind, location: parts.location)
            } else {
                try append(
                    kind, text: inlineText(parts.body, resolution: resolution), location: parts.location,
                    level: level)
            }
        }

        private mutating func visitCaptions(_ captions: [DocLangElement]) throws {
            for caption in captions { try visit(caption) }
        }

        private mutating func appendTable(
            _ children: ArraySlice<DocLangNode>, location: DoclingBoundingBox?
        ) throws {
            switch try DocLangTableParser.parse(Array(children), resolution: resolution) {
            case .grid(let grid):
                let text = grid.map { $0.map(\.text).joined(separator: "\t") }.joined(separator: "\n")
                try append(.table, text: text, location: location, grid: grid)
            case .readableText(let text):
                isPartial = true
                try append(.text, text: text, location: location)
            }
        }

        private mutating func visitMixedText(
            _ children: ArraySlice<DocLangNode>, kind: DoclingBlockKind, location: DoclingBoundingBox?,
            marker: String = ""
        ) throws {
            var start = children.startIndex
            var marker = marker
            for index in children.indices {
                guard case .element(let child) = children[index],
                    nestedBlocks.contains(child.name) || (kind == .listItem && child.name == "text")
                else { continue }

                try appendInline(children[start..<index], kind: kind, location: location, marker: &marker)
                if child.name == "text" {
                    do {
                        guard child.usesInheritedNamespace else {
                            throw unsupported("Unsupported embedded DocLang namespace.")
                        }
                        let parts = try content(child.children[...], resolution: resolution)
                        try visitCaptions(parts.captions)
                        try appendInline(
                            parts.body, kind: kind, location: parts.location ?? location, marker: &marker)
                    } catch let error as TractandaError where error.code == "unsupportedDocumentOutput" {
                        isPartial = true
                    }
                } else {
                    try visit(child)
                }
                start = index + 1
            }
            try appendInline(children[start...], kind: kind, location: location, marker: &marker)
        }

        private mutating func appendInline(
            _ children: ArraySlice<DocLangNode>, kind: DoclingBlockKind, location: DoclingBoundingBox?,
            marker: inout String
        ) throws {
            do {
                let text = try inlineText(children, resolution: resolution)
                if !text.isEmpty {
                    try append(kind, text: marker.isEmpty ? text : marker + " " + text, location: location)
                    marker = ""
                }
            } catch let error as TractandaError where error.code == "unsupportedDocumentOutput" {
                isPartial = true
            }
        }

        private mutating func visitList(_ element: DocLangElement) throws {
            let parts = try content(element.children[...], resolution: resolution)
            try visitCaptions(parts.captions)
            let children = parts.body
            var divider: (element: DocLangElement, start: Int)?
            for index in children.indices {
                if case .element(let child) = children[index], child.name == "ldiv" {
                    if let divider { try visitListItem(divider.element, children[divider.start..<index]) }
                    divider = (child, index + 1)
                } else if divider == nil && !children[index].isWhitespace {
                    isPartial = true
                }
            }
            if let divider { try visitListItem(divider.element, children[divider.start...]) }
        }

        private mutating func visitListItem(_ divider: DocLangElement, _ children: ArraySlice<DocLangNode>)
            throws
        {
            guard divider.attributes.isEmpty else {
                isPartial = true
                return
            }
            let marker: String
            do {
                let markerNodes = divider.children.filter { !$0.isWhitespace }
                if markerNodes.isEmpty {
                    marker = ""
                } else {
                    guard markerNodes.count == 1, case .element(let element) = markerNodes[0],
                        element.name == "marker", element.attributes.isEmpty
                    else { throw unsupported("Unsupported DocLang list marker.") }
                    let parts = try content(element.children[...], resolution: resolution)
                    marker = try inlineText(parts.body, resolution: resolution)
                }
            } catch let error as TractandaError where error.code == "unsupportedDocumentOutput" {
                isPartial = true
                marker = ""
            }
            do {
                let parts = try content(children, resolution: resolution)
                try visitCaptions(parts.captions)
                try visitMixedText(parts.body, kind: .listItem, location: parts.location, marker: marker)
            } catch let error as TractandaError where error.code == "unsupportedDocumentOutput" {
                isPartial = true
            }
        }

        private mutating func append(
            _ kind: DoclingBlockKind, text: String, location: DoclingBoundingBox?, level: Int? = nil,
            grid: [[DoclingTableCell]]? = nil
        ) throws {
            guard !text.isEmpty || grid != nil else { return }
            let start = byteEnd + (blocks.isEmpty ? 0 : 1)
            let end = start + text.utf8.count
            guard end <= DoclingParsedPage.maximumTextBytes, blocks.count < DoclingParsedPage.maximumBlocks
            else {
                throw TractandaError("resourceLimit", "DocLang page exceeds its text or block limit.")
            }
            blocks.append(
                try DoclingBlock(
                    kind: kind, headingLevel: level, location: location, text: text, table: grid,
                    textByteStart: start, textByteEnd: end))
            byteEnd = end
        }
    }
}
