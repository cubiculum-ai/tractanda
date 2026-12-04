import DoclingRGB
import DoclingRaster
import Foundation
import MLX
import MLXLMCommon
import TractandaClient

/// The verified model asset supplies the window, while the actual prepared
/// input supplies the text plus expanded image positions occupying that window.
struct NativePageGeneration {
    private struct Configuration: Decodable {
        struct Text: Decodable {
            let maxPositionEmbeddings: Int
            enum CodingKeys: String, CodingKey { case maxPositionEmbeddings = "max_position_embeddings" }
        }
        let textConfig: Text
        enum CodingKeys: String, CodingKey { case textConfig = "text_config" }
    }

    let contextLimit: Int

    init(modelDirectory: URL) throws {
        let config = try JSONDecoder().decode(
            Configuration.self, from: Data(contentsOf: modelDirectory.appendingPathComponent("config.json")))
        contextLimit = config.textConfig.maxPositionEmbeddings
        try require(
            (2...DocumentGenerationLimits.maximumContext).contains(contextLimit),
            "Pinned text model context is unsupported.")
    }

    struct AttemptEvidence {
        let promptTokens: Int
        let maxTokens: Int
        let sampledTokens: Int
        let output: DoclingPageRegions.Attempt
        let stopReason: String
        let rows: Range<Int>
        let seconds: Double

        var metadata: [String: Any] {
            [
                "rows": [rows.lowerBound, rows.upperBound],
                "promptTokens": promptTokens, "maxTokens": maxTokens,
                "tokensGenerated": output.generatedTokens, "sampledTokens": sampledTokens,
                "stopReason": stopReason, "rawBytes": output.rawDocTags.utf8.count,
                "rawSHA256": sha256(Data(output.rawDocTags.utf8)), "seconds": seconds,
            ]
        }
    }

    struct Outcome {
        let page: DocumentGeneratedPage?
        let failureCode: String?
        let attempts: [AttemptEvidence]
    }

    func convert(
        _ raster: DocumentRasterPage, context: ModelContext, allowPartialBlocks: Bool = false,
        progress: (String, Int64, Int64) throws -> Void
    ) async throws -> Outcome {
        let eos = PinnedDocumentAssets.eosToken
        let processor = NativeDocumentInput(
            tokenizer: context.tokenizer, traceDirectory: nil, comparisonDirectory: nil)
        let height = raster.rgb.height
        var attempted: [AttemptEvidence] = []
        var cumulative = 0

        func attempt(_ region: DoclingPageRegions.Region) async throws -> DoclingPageRegions.Attempt {
            try Task.checkCancellation()
            try require(
                attempted.count < DocumentGenerationLimits.maximumAttempts,
                "Document region attempt limit exceeded.")
            let first = attempted.isEmpty
            let started = Date.timeIntervalSinceReferenceDate
            let crop = first ? raster.rgb : try region.crop(raster.rgb)
            if first { try progress("prepare", 0, 0) }
            let rgb = MLXArray(Array(crop.bytes)).reshaped(crop.height, crop.width, 3)
            let input = try await processor.prepare(
                input: UserInput(prompt: "Convert this page to docling.", images: [.array(rgb)]))
            let prompt = input.text.tokens.size
            try require(prompt > 0 && prompt < contextLimit, "Prepared prompt fills the model context.")
            // The runtime's token limit includes EOS when requested below.
            let budget = contextLimit - prompt
            if first { try progress("prefill", 0, 0) }
            let stream = try generateTokens(
                input: input, cache: nil,
                parameters: GenerateParameters(maxTokens: budget, temperature: 0, randomSeed: 17),
                context: context, includeStopToken: true)
            var ids: [Int] = []
            ids.reserveCapacity(budget)
            var info: GenerateCompletionInfo?
            for await event in stream {
                try Task.checkCancellation()
                switch event {
                case .token(let id):
                    try require(ids.count < budget, "Native generation exceeded the model context.")
                    ids.append(id)
                    cumulative += 1
                    if ids.count == 1 || cumulative.isMultiple(of: 16) {
                        try progress(
                            "generate", Int64(cumulative),
                            Int64(DocumentGenerationLimits.maximumProgressTokens))
                    }
                case .prefillProgress(let prefill):
                    if first, ids.isEmpty {
                        try progress(
                            "prefill", Int64(prefill.completedUnitCount), Int64(prefill.totalUnitCount))
                    }
                case .info(let completion):
                    info = completion
                }
            }
            // Stream end includes the runtime's cache/device drain. A .stop can
            // also mean unknown token, so commit only after the actual model EOS.
            try require(
                info?.promptTokenCount == prompt && info?.generationTokenCount == ids.count,
                "Native generation completion counters differ.")
            try progress("generate", Int64(cumulative), Int64(DocumentGenerationLimits.maximumProgressTokens))
            let runtimeStop = info.map { String(describing: $0.stopReason) } ?? "missingCompletion"
            let normal = runtimeStop == "stop" && ids.last == eos
            let unknown = runtimeStop == "stop" && ids.last == context.tokenizer.unknownTokenId
            let sampled = ids.count
            if normal || unknown { ids.removeLast() }
            let decoded = ids.isEmpty ? "" : context.tokenizer.decode(tokenIds: ids, skipSpecialTokens: false)
            let tooLarge = decoded.utf8.count > DoclingParsedPage.maximumRawBytes
            let reason = tooLarge ? "rawLimit" : unknown ? "unknownToken" : runtimeStop
            let output = DoclingPageRegions.Attempt(
                rawDocTags: tooLarge ? "" : decoded, generatedTokens: ids.count,
                stoppedNormally: normal && !tooLarge, lengthLimited: runtimeStop == "length" && !tooLarge)
            attempted.append(
                AttemptEvidence(
                    promptTokens: prompt, maxTokens: budget, sampledTokens: sampled,
                    output: output, stopReason: reason, rows: region.rows,
                    seconds: Date.timeIntervalSinceReferenceDate - started))
            return output
        }

        let whole = try await attempt(DoclingPageRegions.wholePage(height: height))
        var result: (raw: String, tokens: Int, breaks: [Int]?)?
        var partialBlocks: Bool?
        var failureCode = "truncatedDocumentOutput"
        if whole.stoppedNormally, whole.rawDocTags.contains("</doctag>") {
            if (try? DoclingDocTagsParser.parse(whole.rawDocTags)) != nil {
                result = (whole.rawDocTags, whole.generatedTokens, nil)
            } else if allowPartialBlocks,
                (try? DoclingDocTagsParser.parseReadableBlocks(whole.rawDocTags)) != nil
            {
                result = (whole.rawDocTags, whole.generatedTokens, nil)
                partialBlocks = true
            } else {
                failureCode = "unsupportedDocumentOutput"
            }
        } else if whole.lengthLimited,
            let page = try await DoclingPageRegions.recover(
                raster.rgb, wholePageRaw: whole.rawDocTags, convert: attempt)
        {
            result = (page.rawDocTags, page.generatedTokens, page.breaks)
        }
        try progress("drain", 0, 0)
        let page = result.map { recovered in
            DocumentGeneratedPage(
                pageNumber: raster.pageNumber, geometry: raster.geometry,
                rasterSHA256: sha256(raster.rgb.bytes),
                rawDocTags: recovered.raw, generatedTokens: recovered.tokens, stopReason: "stop",
                regionBreaks: recovered.breaks, partialBlocks: partialBlocks)
        }
        return Outcome(page: page, failureCode: page == nil ? failureCode : nil, attempts: attempted)
    }
}
