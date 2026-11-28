import Foundation

/// A known backend descriptor, never an executable installation recipe supplied by a model.
public struct EmbeddingPayload: Codable, Equatable, Sendable {
    public let backend: String
    public let modelDirectory: String
    public let model: String
    public let modelRevision: String
    public let dimensions: Int
    public var runtimeSource: RuntimeSourcePayload? = nil

    /// Retained solely to recognize the installer-owned pilot configuration during upgrade.
    /// New bundles must use `granite`.
    static let legacyQwen = EmbeddingPayload(
        backend: "vmlx-qwen3-f32-v1", modelDirectory: "models/qwen3-embedding-0.6b",
        model: "tractanda-qwen3-embedding-0.6b-vmlx-fp32-97b0c614",
        modelRevision:
            "97b0c614be4d77ee51c0cef4e5f07c00f9eb65b3:weights-bf16:compute-f32:0437e45c94563b09e13cb7a64478fc406947a93cb34a7e05870fc8dcd48e23fd:vmlx-d47c8d0dad91d8c0628a24a5a2c4cada082dc2ee",
        dimensions: 1024)

    public static let granite = EmbeddingPayload(
        backend: "vmlx-granite-embedding-f32-v1",
        modelDirectory: "models/granite-embedding-311m-multilingual-r2",
        model: "tractanda-granite-embedding-311m-multilingual-r2-vmlx-fp32-44399559",
        modelRevision:
            "44399559930365213510b1ee2eb15ded83374f0e:weights-bf16:compute-f32:dcb6431bfa6e817fe100a2b0521360cec3383963b03fa966b685de18ca310d31:vmlx-61a4b20d4ad01b10466e8fc94c50402a9f994430",
        dimensions: 768)

    static func sameModelRecipe(_ lhs: Self?, _ rhs: Self?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.backend == rhs.backend && lhs.modelDirectory == rhs.modelDirectory
            && lhs.model == rhs.model && lhs.modelRevision == rhs.modelRevision
            && lhs.dimensions == rhs.dimensions
    }

    func validate(files: [BundleManifest.File], provisioned: Bool = false) throws {
        if let source = runtimeSource {
            try source.validate(files: files)
            try source.requireAdmission(component: "embeddings")
            let prefix = Self.granite.modelRevision.components(separatedBy: ":vmlx-")[0]
            guard backend == Self.granite.backend, modelDirectory == Self.granite.modelDirectory,
                model == Self.granite.model, dimensions == Self.granite.dimensions,
                modelRevision == prefix + ":runtime-code-" + source.runtimeCodeSHA256
            else { throw SetupError("Unsupported selected-source embedding model recipe.") }
        } else if self != Self.granite {
            throw SetupError("This preview does not support the bundled embedding descriptor.")
        }
        let names = Set(files.map(\.path))
        let required = [
            "bin/tractanda-embeddings", "licenses/Granite/LICENSE", "licenses/Granite/README.md",
            modelDirectory + "/model.safetensors", modelDirectory + "/config.json",
            modelDirectory + "/1_Pooling/config.json", modelDirectory + "/config_sentence_transformers.json",
            modelDirectory + "/modules.json", modelDirectory + "/sentence_bert_config.json",
            modelDirectory + "/special_tokens_map.json", modelDirectory + "/tokenizer.json",
            modelDirectory + "/tokenizer_config.json",
        ]
        for path in required where !provisioned || !path.hasPrefix(modelDirectory + "/") {
            guard names.contains(path) else { throw SetupError("Missing embedding payload file: \(path)") }
        }
    }
}
