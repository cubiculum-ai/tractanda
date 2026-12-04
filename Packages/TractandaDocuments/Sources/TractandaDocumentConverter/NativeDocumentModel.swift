import Foundation
import MLX
import MLXHuggingFace
import MLXLMCommon
import MLXNN
import MLXVLM
import VMLXTokenizers

enum NativeDocumentModel {
    static func load(from directory: URL, expectedWeights: [String: [Int]]) async throws -> ModelContext {
        var context = try await VLMModelFactory.shared.load(
            from: directory, using: #huggingFaceTokenizerLoader())
        try PinnedDocumentAssets.verifyEndTokens(context.configuration.eosTokenIds)
        try require(context.configuration.extraEOSTokens.isEmpty, "Unexpected extra document end tokens.")
        try configure(context.model, expectedWeights: expectedWeights)
        context.processor = NativeDocumentInput(
            tokenizer: context.tokenizer, traceDirectory: nil, comparisonDirectory: nil)
        return context
    }

    static var inferenceDType: DType {
        #if os(Linux)
            .float32
        #else
            .bfloat16
        #endif
    }

    static func configure(_ model: any LanguageModel, expectedWeights: [String: [Int]]) throws {
        let parameters = model.parameters().flattened()
        let shapes = Dictionary(uniqueKeysWithValues: parameters.map { ($0.0, $0.1.shape) })
        try require(shapes == expectedWeights, "Loaded model weights differ.")

        #if os(Linux)
            try require(
                parameters.allSatisfy { $0.1.dtype == .bfloat16 }, "Loaded weights are not BF16.")
            let widened = parameters.map { name, tensor in
                let value = tensor.asType(inferenceDType)
                // Materialize each cast so its pending MLX graph can be released before the next.
                eval(value)
                return (name, value)
            }
            try model.update(
                parameters: ModuleParameters.unflattened(widened), verify: [.noUnusedKeys, .shapeMismatch])
            try require(
                model.parameters().flattened().allSatisfy { $0.1.dtype == inferenceDType },
                "Configured weights are not FP32.")
        #else
            let visionWeight = parameters.first { $0.0 == "vision_model.embeddings.patch_embedding.weight" }
            try require(visionWeight?.1.dtype == inferenceDType, "Loaded vision weights are not BF16.")
        #endif
        model.train(false)
    }
}
