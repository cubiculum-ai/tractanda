import DoclingRGB
import Foundation

#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif

struct PinnedDocumentAssets: Decodable {
    static let eosToken = 100257
    static let imageSequenceLength = 64

    struct File: Decodable {
        let file: String
        let bytes: Int
        let sha256: String
    }

    let revision: String
    let files: [File]

    static func bundled() throws -> Self {
        let url = Bundle.module.url(forResource: "ModelAssets", withExtension: "json")!
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    static func verifyEndTokens(_ tokens: Set<Int>) throws {
        try require(tokens == [eosToken], "Pinned document EOS differs.")
    }

    func verify(
        in directory: URL, revision expectedRevision: String,
        progress: ((Int64, Int64) throws -> Void)? = nil
    ) throws {
        let names = Set(files.map(\.file))
        try require(
            revision == expectedRevision && files.count == 14 && names.count == files.count,
            "Invalid pinned model manifest.")
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        // The shared loader can discover other weights and loader-changing sidecars.
        try require(Set(entries) == names, "Foreign or incomplete pinned document assets.")

        let totalBytes = files.reduce(Int64(0)) { $0 + Int64($1.bytes) }
        var verifiedBytes: Int64 = 0
        for asset in files {
            let url = directory.appendingPathComponent(asset.file)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            try require(
                attributes[.type] as? FileAttributeType == .typeRegular
                    && (attributes[.size] as? NSNumber)?.intValue == asset.bytes,
                "Pinned model asset size/type differs.")
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hasher = SHA256()
            while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                hasher.update(data: bytes)
                verifiedBytes += Int64(bytes.count)
                try progress?(verifiedBytes, totalBytes)
            }
            let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            try require(actual == asset.sha256, "Pinned model asset hash differs.")
        }
        try Self.verifyProcessor(in: directory)
    }

    private struct ImageProcessor: Decodable {
        struct Size: Decodable {
            let longestEdge: Int
            enum CodingKeys: String, CodingKey { case longestEdge = "longest_edge" }
        }

        let processorClass: String
        let imageMean: [Double]
        let imageStandardDeviation: [Double]
        let size: Size
        let maxImageSize: Size

        enum CodingKeys: String, CodingKey {
            case processorClass = "processor_class"
            case imageMean = "image_mean"
            case imageStandardDeviation = "image_std"
            case size
            case maxImageSize = "max_image_size"
        }
    }

    private struct Processor: Decodable {
        let processorClass: String
        let imageSequenceLength: Int

        enum CodingKeys: String, CodingKey {
            case processorClass = "processor_class"
            case imageSequenceLength = "image_seq_len"
        }
    }

    private static func verifyProcessor(in directory: URL) throws {
        let decoder = JSONDecoder()
        let image = try decoder.decode(
            ImageProcessor.self,
            from: Data(contentsOf: directory.appendingPathComponent("preprocessor_config.json")))
        let processor = try decoder.decode(
            Processor.self, from: Data(contentsOf: directory.appendingPathComponent("processor_config.json")))
        try require(
            image.processorClass == "Idefics3Processor" && processor.processorClass == image.processorClass
                && image.imageMean == [0.5, 0.5, 0.5] && image.imageStandardDeviation == [0.5, 0.5, 0.5]
                && image.size.longestEdge == DoclingRGBProfile.enlargedSize
                && image.maxImageSize.longestEdge == DoclingRGBProfile.tileSize
                && processor.imageSequenceLength == imageSequenceLength,
            "Pinned document processor profile differs.")
    }
}
