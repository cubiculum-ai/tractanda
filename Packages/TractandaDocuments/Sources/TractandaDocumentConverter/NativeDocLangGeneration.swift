import DoclingRaster
import Foundation
import MLX
import MLXHuggingFace
import MLXLMCommon
import MLXVLM
import TractandaClient
import VMLXTokenizers

struct NativeDocLangGeneration {
    private let context: ModelContext
    private let contextLimit: Int

    static var isSupported: Bool {
        #if TRACTANDA_DOCLING_V2
            true
        #else
            false
        #endif
    }

    struct Outcome {
        let page: DocumentGeneratedDocLangPage?
        let isPartial: Bool
        let failureCode: String?
        let rawDocLang: String
        let evidence: [String: Any]
    }

    static func load(from directory: URL, profile: DocumentModelProfile) async throws -> Self {
        #if TRACTANDA_DOCLING_V2
            let context = try await VLMModelFactory.shared.load(
                from: directory, using: #huggingFaceTokenizerLoader())
            guard let model = context.model as? GraniteDocling,
                let processor = context.processor as? GraniteDoclingProcessor,
                model.config.textConfig.maxPositionEmbeddings == profile.maximumContext,
                (model.config.densityRouterHiddenSize != nil) == (profile == .granite500mV2),
                !processor.config.fineRoute,
                processor.config.imageSeqLen == model.config.coarseTokensPerTile,
                context.configuration.eosTokenIds == [eosToken],
                context.configuration.extraEOSTokens.isEmpty,
                context.tokenizer.eosTokenId == eosToken,
                context.tokenizer.unknownTokenId != eosToken
            else {
                throw TractandaError("pinnedModelMismatch", "Loaded Granite Docling V2 profile differs.")
            }
            let expected = try expectedWeights(in: directory, model: model)
            try require(
                model.parameters().flattened().allSatisfy { $0.1.dtype == .bfloat16 },
                "Loaded Granite Docling V2 weights are not BF16.")
            try NativeDocumentModel.configure(model, expectedWeights: expected)
            model.automaticFineRoute = profile == .granite500mV2
            return Self(context: context, contextLimit: model.config.textConfig.maxPositionEmbeddings)
        #else
            throw TractandaError(
                "modelUnavailable", "This helper was built without Granite Docling V2 inference.")
        #endif
    }

    func convert(
        _ raster: DocumentRasterPage, progress: (String, Int64, Int64) throws -> Void
    ) async throws -> Outcome {
        #if TRACTANDA_DOCLING_V2
            try Task.checkCancellation()
            try progress("prepare", 0, 0)
            let rgb = MLXArray(Array(raster.rgb.bytes)).reshaped(raster.rgb.height, raster.rgb.width, 3)
            let input = try await context.processor.prepare(
                input: UserInput(prompt: "<doclang>", images: [.array(rgb)]))
            let preparedPrompt = input.text.tokens.size
            let preparedBudget = try tokenBudget(promptCount: preparedPrompt)
            try Task.checkCancellation()
            try progress("prefill", 0, 0)
            let iterator: TokenIterator
            let budget: Int
            let prompt: Int
            // The learned 500M router may expand coarse image markers during prefill. The
            // iterator gives us their actual count without running the vision encoder again.
            do {
                iterator = try TokenIterator(
                    input: input, model: context.model, cache: nil,
                    parameters: GenerateParameters(maxTokens: preparedBudget, temperature: 0, randomSeed: 17),
                    tokenizer: context.tokenizer, stopTokenIDs: [Self.eosToken])
                prompt = iterator.promptTokenIds.count
                budget = try tokenBudget(promptCount: prompt)
                try Task.checkCancellation()
            } catch {
                StreamOrDevice.default.stream.synchronize()
                throw error
            }
            let promptDigest = Self.tokenDigest(iterator.promptTokenIds)
            let (stream, task) = generateTokenTask(
                promptTokenCount: prompt, modelConfiguration: context.configuration,
                tokenizer: context.tokenizer,
                iterator: BoundedDocLangIterator(base: iterator, budget: budget),
                includeStopToken: true)
            var ids: [Int] = []
            var completion: GenerateCompletionInfo?
            do {
                try progress("prefill", Int64(prompt), Int64(prompt))
                for await event in stream {
                    try Task.checkCancellation()
                    switch event {
                    case .token(let token):
                        try require(
                            ids.count < budget, "Native DocLang generation exceeded the model context.")
                        ids.append(token)
                        if ids.count == 1 || ids.count.isMultiple(of: 16) {
                            try progress("generate", Int64(ids.count), Int64(contextLimit))
                        }
                    case .prefillProgress: break
                    case .info(let info): completion = info
                    }
                }
                await task.value
                try Task.checkCancellation()
            } catch {
                task.cancel()
                await task.value
                throw error
            }
            guard let completion, completion.generationFailure == nil,
                completion.promptTokenCount == prompt, completion.generationTokenCount == ids.count
            else {
                throw TractandaError("nativePageFailed", "Native DocLang generation failed.")
            }
            let sampled = ids.count
            let sampledDigest = Self.tokenDigest(ids)
            try progress("generate", Int64(sampled), Int64(contextLimit))
            try progress("drain", 0, 0)
            let runtimeStop = String(describing: completion.stopReason)
            let stopToken = runtimeStop == "stop" ? ids.last : nil
            let eos = stopToken == Self.eosToken
            let unknown = stopToken.map { $0 == context.tokenizer.unknownTokenId } ?? false
            if eos || unknown { ids.removeLast() }

            let raw = ids.isEmpty ? "" : context.tokenizer.decode(tokenIds: ids, skipSpecialTokens: false)
            let tooLarge = raw.utf8.count > DoclingParsedPage.maximumRawBytes
            let retained = tooLarge ? "" : raw
            let stop = tooLarge ? "rawLimit" : unknown ? "unknownToken" : runtimeStop
            let projection = eos && !tooLarge ? try? DocLangParser.parse(raw) : nil
            let rasterDigest = sha256(raster.rgb.bytes)
            let page = projection.map { _ in
                DocumentGeneratedDocLangPage(
                    pageNumber: raster.pageNumber, geometry: raster.geometry, rasterSHA256: rasterDigest,
                    generatedTokens: ids.count, stopReason: "stop", rawDocLang: raw)
            }
            let failureCode: String? =
                page != nil ? nil : eos && !tooLarge ? "unsupportedDocumentOutput" : "truncatedDocumentOutput"
            let evidence: [String: Any] = [
                "pageNumber": raster.pageNumber, "textContext": contextLimit, "maxTokens": budget,
                "promptTokens": prompt, "preparedPromptTokens": preparedPrompt,
                "tokensGenerated": ids.count, "sampledTokens": sampled,
                "promptIDsLittleEndianInt32SHA256": promptDigest,
                "sampledIDsLittleEndianInt32SHA256": sampledDigest,
                "stopReason": stop, "eosObserved": eos, "eosTokenID": Self.eosToken,
                "rawSHA256": sha256(Data(retained.utf8)), "rawBytes": retained.utf8.count,
                "rasterSHA256": rasterDigest, "rasterShape": [raster.rgb.height, raster.rgb.width, 3],
                "partialBlocks": projection?.isPartial ?? false,
            ]
            return Outcome(
                page: page, isPartial: projection?.isPartial ?? false, failureCode: failureCode,
                rawDocLang: retained, evidence: evidence)
        #else
            throw TractandaError(
                "modelUnavailable", "This helper was built without Granite Docling V2 inference.")
        #endif
    }

    #if TRACTANDA_DOCLING_V2
        private static let eosToken = 100257

        private static func tokenDigest(_ ids: [Int]) -> String {
            var bytes = Data(capacity: ids.count * MemoryLayout<Int32>.size)
            for id in ids {
                var token = Int32(truncatingIfNeeded: id).littleEndian
                withUnsafeBytes(of: &token) { bytes.append(contentsOf: $0) }
            }
            return sha256(bytes)
        }

        private func tokenBudget(promptCount: Int) throws -> Int {
            try require(
                promptCount > 0 && promptCount < contextLimit,
                "Prepared DocLang prompt fills the model context.")
            return contextLimit - promptCount
        }

        private struct TensorHeader: Decodable {
            let shape: [Int]
            let dtype: String
        }

        private static func expectedWeights(in directory: URL, model: GraniteDocling) throws -> [String:
            [Int]]
        {
            // Admission has verified the file's bytes. Compare the full runtime parameter map
            // with the checkpoint header under the shared model's key and shape normalization.
            let file = try FileHandle(forReadingFrom: directory.appendingPathComponent("model.safetensors"))
            defer { try? file.close() }
            let prefix = try file.read(upToCount: 8) ?? Data()
            try require(prefix.count == 8, "Missing Granite Docling V2 weight header.")
            let length = prefix.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
            try require(length > 0 && length <= 4 * 1024 * 1024, "Weight header exceeds its limit.")
            let bytes = try file.read(upToCount: Int(length)) ?? Data()
            try require(bytes.count == Int(length), "Incomplete Granite Docling V2 weight header.")
            guard var object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                throw TractandaError("pinnedModelMismatch", "Invalid Granite Docling V2 weight header.")
            }
            object.removeValue(forKey: "__metadata__")
            let headers = try JSONDecoder().decode(
                [String: TensorHeader].self, from: JSONSerialization.data(withJSONObject: object))
            // These lazy tensors are used only to apply the shared key/shape contract to the
            // header. Inference uses the actual, separately loaded checkpoint parameters.
            let shapes = model.sanitize(weights: headers.mapValues { zeros($0.shape, dtype: .bfloat16) })
            try require(
                !shapes.isEmpty
                    && headers.allSatisfy {
                        $0.value.dtype == "BF16" || $0.key.contains("position_ids")
                    },
                "Unsupported Granite Docling V2 weight dtype.")
            return shapes.mapValues(\.shape)
        }
    #endif
}

#if TRACTANDA_DOCLING_V2
    /// Bounds the shared iterator using the post-router context occupancy. Each page has a new
    /// cache, so there is no prefix persistence to forward at stream completion.
    private struct BoundedDocLangIterator: TokenIteratorProtocol {
        var base: TokenIterator
        let budget: Int

        var maxTokens: Int? { budget }
        var tokenCount: Int { base.tokenCount }
        var promptPrefillTime: TimeInterval { base.promptPrefillTime }
        var promptTokenIds: [Int] { base.promptTokenIds }
        var generationFailure: GenerationFailure? { base.generationFailure }

        mutating func next() -> Int? {
            guard tokenCount < budget else { return nil }
            return base.next()
        }
    }
#endif
