import Foundation

enum DocLangTableProjection {
    case grid([[DoclingTableCell]])
    case readableText(String)
}

/// OTSL continuation tokens occupy grid positions; text belongs only to anchors.
enum DocLangTableParser {
    private struct Slot {
        let marker: String
        var content: [DocLangNode] = []
    }

    private struct Extent {
        var lastRow: Int
        var lastColumn: Int
        var count: Int
    }

    private static let anchors: Set<String> = ["fcel", "ched", "rhed", "corn", "srow", "ecel"]
    private static let continuations: Set<String> = ["lcel", "ucel", "xcel"]

    private static func text(for slot: Slot, resolution: DocLangParser.Resolution) throws -> String {
        let parts = try DocLangParser.content(slot.content[...], resolution: resolution)
        guard parts.captions.isEmpty else {
            throw DocLangParser.unsupported("Unsupported table cell caption.")
        }
        let body = Array(
            parts.body.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed())
        let value: String
        if body.count == 1, case .element(let element) = body[0], element.name == "text" {
            let nested = try DocLangParser.content(element.children[...], resolution: resolution)
            guard element.attributes.isEmpty, nested.captions.isEmpty else {
                throw DocLangParser.unsupported("Unsupported table cell text.")
            }
            value = try DocLangParser.inlineText(Array(nested.body), resolution: resolution)
        } else {
            value = try DocLangParser.inlineText(body, resolution: resolution)
        }
        guard anchors.contains(slot.marker) || value.isEmpty else {
            throw DocLangParser.unsupported("DocLang table continuation has content.")
        }
        guard slot.marker != "ecel" || value.isEmpty else {
            throw DocLangParser.unsupported("DocLang empty table cell has content.")
        }
        return value
    }

    static func parse(_ children: [DocLangNode], resolution: DocLangParser.Resolution) throws
        -> DocLangTableProjection
    {
        var rows: [[Slot]] = []
        var row: [Slot] = []
        var slotCount = 0
        for node in children {
            if case .element(let element) = node,
                anchors.contains(element.name) || continuations.contains(element.name) || element.name == "nl"
            {
                guard element.selfClosing, element.attributes.isEmpty, element.children.isEmpty else {
                    throw DocLangParser.unsupported("Invalid DocLang table token.")
                }
                if element.name == "nl" {
                    guard !row.isEmpty, rows.count < 512 else {
                        throw DocLangParser.unsupported("Invalid DocLang table row.")
                    }
                    rows.append(row)
                    row = []
                } else {
                    guard row.count < 512, slotCount < 16_384 else {
                        throw DocLangParser.unsupported("DocLang table exceeds slot limit.")
                    }
                    slotCount += 1
                    row.append(Slot(marker: element.name))
                }
            } else if row.isEmpty {
                guard node.isWhitespace else {
                    throw DocLangParser.unsupported("Orphan DocLang table content.")
                }
            } else {
                row[row.count - 1].content.append(node)
            }
        }
        if !row.isEmpty {
            guard rows.count < 512 else {
                throw DocLangParser.unsupported("DocLang table exceeds row limit.")
            }
            rows.append(row)
        }
        guard !rows.isEmpty else { throw DocLangParser.unsupported("Empty DocLang table.") }
        var textRows: [[String]] = []
        for row in rows {
            var values: [String] = []
            for slot in row {
                values.append(try text(for: slot, resolution: resolution))
            }
            textRows.append(values)
        }
        let fallback = textRows.map { $0.filter { !$0.isEmpty }.joined(separator: "\t") }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        let columns = rows[0].count
        guard rows.count <= 32, columns <= 32, rows.allSatisfy({ $0.count == columns }) else {
            return .readableText(fallback)
        }
        struct Position: Hashable {
            let row: Int
            let column: Int
        }
        var owners = Array(repeating: [Position?](repeating: nil, count: columns), count: rows.count)
        var valid = true
        for r in rows.indices {
            for c in 0..<columns {
                let marker = rows[r][c].marker
                let owner: Position?
                switch marker {
                case "lcel": owner = c > 0 ? owners[r][c - 1] : nil
                case "ucel": owner = r > 0 ? owners[r - 1][c] : nil
                case "xcel":
                    let left = c > 0 ? owners[r][c - 1] : nil
                    let up = r > 0 ? owners[r - 1][c] : nil
                    owner = left == up ? left : nil
                default: owner = Position(row: r, column: c)
                }
                if owner == nil { valid = false }
                if let owner, continuations.contains(marker) {
                    let expected: String
                    if r == owner.row {
                        expected = "lcel"
                    } else if c == owner.column {
                        expected = "ucel"
                    } else {
                        expected = "xcel"
                    }
                    if marker != expected { valid = false }
                }
                owners[r][c] = owner
            }
        }
        guard valid else { return .readableText(fallback) }
        var extents: [Position: Extent] = [:]
        for row in rows.indices {
            for column in 0..<columns {
                guard let owner = owners[row][column] else { return .readableText(fallback) }
                var extent = extents[owner] ?? Extent(lastRow: owner.row, lastColumn: owner.column, count: 0)
                extent.lastRow = max(extent.lastRow, row)
                extent.lastColumn = max(extent.lastColumn, column)
                extent.count += 1
                extents[owner] = extent
            }
        }
        for (owner, extent) in extents {
            let height = extent.lastRow - owner.row + 1
            let width = extent.lastColumn - owner.column + 1
            if height * width != extent.count { valid = false }
        }
        guard valid else { return .readableText(fallback) }
        var grid: [[DoclingTableCell]] = []
        for r in rows.indices {
            var result: [DoclingTableCell] = []
            for c in 0..<columns {
                let position = Position(row: r, column: c)
                if owners[r][c] != position {
                    result.append(try DoclingTableCell(kind: .empty, text: ""))
                } else {
                    guard let extent = extents[position],
                        let kind = DoclingTableCellKind(rawValue: rows[r][c].marker)
                    else {
                        return .readableText(fallback)
                    }
                    let h = extent.lastRow - r + 1
                    let w = extent.lastColumn - c + 1
                    result.append(
                        try DoclingTableCell(
                            kind: kind, text: textRows[r][c], rowSpan: h > 1 ? h : nil,
                            columnSpan: w > 1 ? w : nil))
                }
            }
            grid.append(result)
        }
        return .grid(grid)
    }
}
