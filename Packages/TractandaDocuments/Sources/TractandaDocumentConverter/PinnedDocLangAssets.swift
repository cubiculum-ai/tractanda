import Foundation
import TractandaClient

#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif

// These are artifact identities, not runtime or feature admission. In particular,
// the 2B receipt describes IBM's original BF16 checkpoint, not its MLX 8-bit release.
struct PinnedDocLangAssets: Decodable {
    struct File: Decodable {
        let file: String
        let bytes: Int
        let sha256: String
    }
    let revision: String
    let files: [File]

    static func verify(
        in directory: URL, profile: DocumentModelProfile,
        progress: ((Int64, Int64) throws -> Void)? = nil
    ) throws {
        let resource: String
        switch profile {
        case .granite500mV2: resource = "DocLang500MAssets"
        case .granite2bV2: resource = "DocLang2BAssets"
        default: throw NSError(domain: "PinnedDocLangAssets", code: 1)
        }
        guard let url = Bundle.module.url(forResource: resource, withExtension: "json") else {
            throw NSError(domain: "PinnedDocLangAssets", code: 2)
        }
        let manifest = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        try manifest.verify(in: directory, revision: profile.modelRevision, progress: progress)
    }

    func verify(
        in directory: URL, revision expectedRevision: String,
        progress: ((Int64, Int64) throws -> Void)? = nil
    ) throws {
        let names = Set(files.map(\.file))
        let required: Set<String> = [
            "chat_template.jinja", "config.json", "generation_config.json",
            "model.safetensors", "processor_config.json", "tokenizer.json", "tokenizer_config.json",
        ]
        try require(
            revision == expectedRevision && files.count == required.count && names == required,
            "Invalid pinned DocLang model manifest.")
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try require(
            Set(entries) == names,
            "Foreign or incomplete pinned DocLang assets.")
        var total: Int64 = 0
        for asset in files {
            let attributes = try FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent(asset.file).path)
            guard let size = (attributes[.size] as? NSNumber)?.int64Value else {
                throw NSError(domain: "PinnedDocLangAssets", code: 3)
            }
            try require(
                attributes[.type] as? FileAttributeType == .typeRegular && size >= 0
                    && size == Int64(asset.bytes), "Pinned DocLang asset size/type differs.")
            let (sum, overflow) = total.addingReportingOverflow(size)
            try require(!overflow, "Pinned DocLang assets exceed size limit.")
            total = sum
        }
        var verified: Int64 = 0
        for asset in files {
            let handle = try FileHandle(forReadingFrom: directory.appendingPathComponent(asset.file))
            defer { try? handle.close() }
            var hasher = SHA256()
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                hasher.update(data: data)
                verified += Int64(data.count)
                try progress?(verified, total)
            }
            let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            try require(actual == asset.sha256, "Pinned DocLang asset hash differs.")
        }
    }
}
