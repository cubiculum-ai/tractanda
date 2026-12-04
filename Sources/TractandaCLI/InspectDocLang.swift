import Foundation
import TractandaClient

/// Inspect the same projection a saved document reader will reproduce, without opening a store.
func inspectDocLang(_ args: [String]) throws {
    guard args.count == 1 || (args.count == 2 && args[1] == "--json"), !args[0].hasPrefix("--") else {
        throw TractandaError("usage", "Use tractanda inspect-doclang FILE|- [--json].")
    }
    let fromStdin = args[0] == "-"
    let input =
        try fromStdin ? FileHandle.standardInput : FileHandle(forReadingFrom: URL(fileURLWithPath: args[0]))
    defer { if !fromStdin { try? input.close() } }
    let limit = DoclingParsedPage.maximumRawBytes
    var data = Data()
    while let chunk = try input.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty {
        data.append(chunk)
        guard data.count <= limit else {
            throw TractandaError("resourceLimit", "DocLang exceeds the page byte limit.")
        }
    }
    guard let raw = String(data: data, encoding: .utf8) else {
        throw TractandaError("invalidDocumentOutput", "DocLang requires a UTF-8 transcript.")
    }
    let projection = try DocLangParser.parse(raw)
    if args.count == 2 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        output(try encoder.encode(projection))
    } else {
        if projection.isPartial {
            FileHandle.standardError.write(
                Data("Partial DocLang page: unsupported regions were omitted.\n".utf8))
        }
        output(Data(projection.parsed.text.utf8))
    }
}
