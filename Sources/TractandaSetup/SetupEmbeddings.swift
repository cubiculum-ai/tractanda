import Crypto
import Foundation
import TractandaCore

/// The bounded operational configuration that a managed installer may recognize and restore.
/// It is deliberately separate from canonical items and is only used for an installer-owned bundled
/// embedding transition guarded by the receipt configuration ID and the native service's compare-and-swap.
struct BundledSemanticConfiguration: Codable, Equatable {
    var formatVersion: Int
    var configurationID: String
    var operationID: String
    var endpoint: String
    var model: String
    var modelRevision: String
    var dimensions: Int
    var documentPrefix: String
    var queryPrefix: String
    var chunkBytes: Int
    var overlapBytes: Int
    var pooling: String
    var normalization: String
    var inputEncoding: String
    var providerTimeoutSeconds: Double? = nil

    func object() throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
        guard let object = value as? [String: Any] else {
            throw SetupError("Invalid semantic configuration.")
        }
        return object
    }
}

extension SetupEngine {
    func embeddingDefinitionURL(_ name: String) -> URL {
        serviceBackend.definitionURL(name, role: .embeddings)
    }
    func embeddingLabel(_ name: String) -> String { serviceBackend.label(name, role: .embeddings) }
    func unloadEmbedding(_ receipt: InstallationReceipt) throws {
        guard receipt.embedding != nil else { return }
        try serviceBackend.unload(receipt.instance, role: .embeddings)
    }
    func loadEmbedding(_ receipt: InstallationReceipt) throws {
        guard receipt.embedding != nil else { return }
        if layout17StoppedInstallation.contains(receipt.instance) { return }
        try requireNoLayout17StartHold(receipt.instance)
        try serviceBackend.load(
            receipt.instance, role: .embeddings,
            enableAtBoot: !(try packageStartupIsConfiguring(receipt.instance)))
    }
    func embeddingArguments(_ receipt: InstallationReceipt) throws -> [String]? {
        try requirePackageRelease(receipt.release)
        guard let payload = receipt.embedding else { return nil }
        guard receipt.port < 65535 else {
            throw SetupError("A bundled embedding service needs a port after the HTTP port.")
        }
        let release = URL(fileURLWithPath: receipt.release)
        let artifact = try modelArtifact("granite-embedding-311m-multilingual-r2", release: release)
        var arguments: [String] = []
        if artifact != nil {
            arguments = [
                release.appendingPathComponent("bin/tractanda").path, "models", "run",
                "--manifest", release.appendingPathComponent("models/manifest.json").path,
                "--storage", roots.models.path, "--artifact", "granite-embedding-311m-multilingual-r2",
            ]
            if let adoption = try modelAdoptionDirectory(receipt) { arguments += ["--adopt", adoption] }
            arguments += ["--"]
        }
        arguments += [
            release.appendingPathComponent("bin/tractanda-embeddings").path,
            "--model",
            artifact?.directory(in: roots.models).path
                ?? release.appendingPathComponent(payload.modelDirectory).path,
            "--port", String(receipt.port + 1),
        ]
        return arguments
    }
    func replaceEmbeddingRegistration(_ receipt: inout InstallationReceipt) throws {
        guard let arguments = try embeddingArguments(receipt) else { return }
        let dictionary: [String: Any] = [
            "Label": "ai.tractanda.embeddings." + receipt.instance, "ProgramArguments": arguments,
            "UserName": roots.platform.serviceUser, "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false], "ThrottleInterval": 5, "Umask": 0o077,
            "StandardOutPath": roots.logs.appendingPathComponent(
                receipt.instance + "-embeddings.log"
            ).path,
            "StandardErrorPath": roots.logs.appendingPathComponent(
                receipt.instance + "-embeddings.log"
            ).path,
        ]
        let bytes =
            roots.platform == .linux
            ? try serviceBackend.systemdDefinition(
                instance: receipt.instance, role: .embeddings, arguments: arguments)
            : try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
        try unloadEmbedding(receipt)
        if roots.platform == .linux {
            try publishPackageDefinition(bytes, role: .embeddings, receipt: &receipt)
        } else {
            try writeProtected(bytes, to: embeddingDefinitionURL(receipt.instance), mode: 0o644)
        }
        receipt.embeddingDefinitionSHA256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }
            .joined()
        try writeReceipt(receipt)
        if try layout17MayStartDuringInstallation(receipt.instance) {
            try loadEmbedding(receipt)
            try waitForEmbedding(receipt)
        }
    }
    func waitForEmbedding(_ receipt: InstallationReceipt) throws {
        guard let payload = receipt.embedding else { return }
        // Provisioning is asynchronous. Core install/start never waits for a model or inference.
        if try modelCatalog(URL(fileURLWithPath: receipt.release)) != nil { return }
        try SetupStartupWait.run(
            observe: {
                try self.serviceBackend.startupObservation(receipt.instance, role: .embeddings)
            },
            probe: {
                var observation = "No health response yet."
                let result = try runner.run(
                    "/usr/bin/curl",
                    [
                        "--noproxy", "*", "--fail", "--silent", "--max-time", "2",
                        "http://127.0.0.1:\(receipt.port + 1)/health",
                    ], environment: [:])
                if result.status == 0, let bytes = result.output.data(using: .utf8),
                    let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
                {
                    let ready = object["ready"] as? Bool == true
                    let matchesModel = object["model"] as? String == payload.model
                    let listener = try embeddingListenerState(receipt)
                    if ready && matchesModel && listener.ownsPort { return }
                    observation = "Health ready=\(ready), matching model=\(matchesModel); \(listener.detail)"
                } else {
                    observation =
                        "Health request exit=\(result.status), response bytes=\(result.output.utf8.count)."
                }
                throw SetupError("The bundled embedding service is not ready. " + observation)
            })
    }

    func embeddingListenerState(_ receipt: InstallationReceipt) throws -> (ownsPort: Bool, detail: String) {
        guard let pid = try serviceBackend.mainPID(receipt.instance, role: .embeddings) else {
            return (false, "The owned embedding system service has no running main process.")
        }
        let listener = try runner.run(
            roots.platform == .linux ? "/usr/bin/lsof" : "/usr/sbin/lsof",
            [
                "-nP", "-a", "-p", String(pid),
                "-iTCP:" + String(receipt.port + 1), "-sTCP:LISTEN", "-Fpn",
            ], environment: [:])
        let fields = Set(listener.output.split(separator: "\n").map(String.init))
        let hasPID = fields.contains("p" + String(pid))
        let hasPort = fields.contains("n127.0.0.1:" + String(receipt.port + 1))
        return (
            listener.status == 0 && hasPID && hasPort,
            "PID=\(pid), listener query exit=\(listener.status), matching PID=\(hasPID), matching port=\(hasPort)."
        )
    }

    func semanticConfigurationSnapshot(_ receipt: InstallationReceipt) throws -> BundledSemanticConfiguration?
    {
        let url = URL(fileURLWithPath: receipt.store).appendingPathComponent("semantic.json")
        guard exists(url) else { return nil }
        let data = try Data(contentsOf: url)
        guard data.count <= 65_536 else { throw SetupError("Semantic configuration exceeds 64 KiB.") }
        return try JSONDecoder().decode(BundledSemanticConfiguration.self, from: data)
    }

    func legacyConfiguration(for receipt: InstallationReceipt) -> BundledSemanticConfiguration {
        BundledSemanticConfiguration(
            formatVersion: 2, configurationID: receipt.embeddingConfigurationID,
            operationID: "setup-embedding-v1-" + receipt.instance,
            endpoint: "http://127.0.0.1:\(receipt.port + 1)/v1/embeddings",
            model: EmbeddingPayload.legacyQwen.model,
            modelRevision: EmbeddingPayload.legacyQwen.modelRevision,
            dimensions: EmbeddingPayload.legacyQwen.dimensions, documentPrefix: "",
            queryPrefix:
                "Instruct: Given a Tractanda retrieval query, retrieve relevant item passages\nQuery:",
            chunkBytes: 384, overlapBytes: 64, pooling: "last", normalization: "l2",
            inputEncoding: "item-text-utf8-v2")
    }

    func isSupportedBundledEmbeddingTransition(
        from previous: EmbeddingPayload, to candidate: EmbeddingPayload?
    ) -> Bool {
        guard let candidate, knownBundledEmbeddingRecipe(for: candidate) != nil else { return false }
        if let source = candidate.runtimeSource {
            guard (try? source.requireAdmission(component: "embeddings")) != nil else { return false }
        } else if candidate != .granite {
            return false
        }
        return knownBundledEmbeddingRecipe(for: previous) != nil
    }

    private func knownBundledEmbeddingRecipe(for payload: EmbeddingPayload)
        -> (documentPrefix: String, queryPrefix: String, pooling: String)?
    {
        if payload == .legacyQwen {
            return (
                "", "Instruct: Given a Tractanda retrieval query, retrieve relevant item passages\nQuery:",
                "last"
            )
        }
        guard payload.backend == EmbeddingPayload.granite.backend,
            payload.modelDirectory == EmbeddingPayload.granite.modelDirectory,
            payload.model == EmbeddingPayload.granite.model,
            payload.dimensions == EmbeddingPayload.granite.dimensions
        else { return nil }
        return ("", "", "cls")
    }

    private func receiptConfiguration(for receipt: InstallationReceipt, payload: EmbeddingPayload)
        -> BundledSemanticConfiguration?
    {
        guard let recipe = knownBundledEmbeddingRecipe(for: payload) else { return nil }
        return BundledSemanticConfiguration(
            formatVersion: 2, configurationID: receipt.embeddingConfigurationID,
            operationID: payload == .legacyQwen
                ? "setup-embedding-v1-" + receipt.instance
                : "setup-embedding-v2-" + receipt.instance,
            endpoint: "http://127.0.0.1:\(receipt.port + 1)/v1/embeddings",
            model: payload.model, modelRevision: payload.modelRevision, dimensions: payload.dimensions,
            documentPrefix: recipe.documentPrefix, queryPrefix: recipe.queryPrefix, chunkBytes: 384,
            overlapBytes: 64, pooling: recipe.pooling, normalization: "l2", inputEncoding: "item-text-utf8-v2"
        )
    }

    func isInstallerOwnedBundledConfiguration(
        _ current: BundledSemanticConfiguration, receipt: InstallationReceipt
    ) -> Bool {
        guard let payload = receipt.embedding,
            let expected = receiptConfiguration(for: receipt, payload: payload)
        else { return false }
        return current.formatVersion == expected.formatVersion
            && current.configurationID == expected.configurationID
            && current.endpoint == expected.endpoint
            && current.model == expected.model
            && current.modelRevision == expected.modelRevision
            && current.dimensions == expected.dimensions
            && current.documentPrefix == expected.documentPrefix
            && current.queryPrefix == expected.queryPrefix
            && current.chunkBytes == expected.chunkBytes
            && current.overlapBytes == expected.overlapBytes
            && current.pooling == expected.pooling
            && current.normalization == expected.normalization
            && current.inputEncoding == expected.inputEncoding
    }

    func graniteConfiguration(for receipt: InstallationReceipt, payload: EmbeddingPayload)
        -> BundledSemanticConfiguration
    {
        BundledSemanticConfiguration(
            formatVersion: 2, configurationID: receipt.embeddingConfigurationID,
            operationID: "setup-embedding-v2-" + receipt.instance + "-" + receipt.embeddingConfigurationID,
            endpoint: "http://127.0.0.1:\(receipt.port + 1)/v1/embeddings",
            model: payload.model, modelRevision: payload.modelRevision, dimensions: payload.dimensions,
            documentPrefix: "", queryPrefix: "", chunkBytes: 384, overlapBytes: 64,
            pooling: "cls", normalization: "l2", inputEncoding: "item-text-utf8-v2",
            providerTimeoutSeconds: receipt.embeddingPreviousConfiguration?.providerTimeoutSeconds)
    }

    func prepareBundledEmbeddingUpgrade(_ receipt: inout InstallationReceipt) throws {
        guard receipt.embeddingPreviousConfiguration == nil,
            let current = try semanticConfigurationSnapshot(receipt),
            isInstallerOwnedBundledConfiguration(current, receipt: receipt)
        else {
            throw SetupError("A different semantic configuration exists; the installer did not replace it.")
        }
        receipt.embeddingPreviousConfiguration = current
        receipt.embeddingConfigurationID = try UUID.makeVersion1().uuidString.lowercased()
        receipt.embeddingConfigured = false
    }

    func restoreSemanticConfiguration(
        _ configuration: BundledSemanticConfiguration, after receipt: InstallationReceipt
    ) throws {
        _ = try semanticCall(
            receipt.socket, roots.platform.serviceUser, "TractandaSemantic/configure",
            [
                "configuration": try configuration.object(),
                "expectedConfigurationID": receipt.embeddingConfigurationID,
            ])
    }

    func configureEmbedding(_ receipt: inout InstallationReceipt) throws {
        guard let payload = receipt.embedding,
            !receipt.embeddingConfigured || receipt.embeddingPreviousConfiguration != nil
        else { return }
        let candidate = graniteConfiguration(for: receipt, payload: payload)
        let expected = receipt.embeddingPreviousConfiguration?.configurationID
        let current = try semanticCall(
            receipt.socket, roots.platform.serviceUser, "TractandaSemantic/status", [:])
        if current["enabled"] as? Bool == true,
            current["configurationID"] as? String == receipt.embeddingConfigurationID,
            try semanticConfigurationSnapshot(receipt) == candidate
        {
            receipt.embeddingConfigured = true
            try writeReceipt(receipt)
            return
        }
        if current["enabled"] as? Bool == true,
            current["configurationID"] as? String != receipt.embeddingConfigurationID,
            current["configurationID"] as? String != expected
        {
            throw SetupError("A different semantic configuration exists; the installer did not replace it.")
        }
        var arguments: [String: Any] = ["configuration": try candidate.object()]
        if let expected { arguments["expectedConfigurationID"] = expected }
        _ = try semanticCall(
            receipt.socket, roots.platform.serviceUser, "TractandaSemantic/configure", arguments)
        receipt.embeddingConfigured = true
        try writeReceipt(receipt)
    }

    func configureStoppedBundledEmbedding(_ receipt: inout InstallationReceipt) throws {
        guard let previous = receipt.embeddingPreviousConfiguration, let payload = receipt.embedding else {
            return
        }
        let encoder = JSONEncoder()
        let candidate = graniteConfiguration(for: receipt, payload: payload)
        let result = try runner.run(
            "/usr/bin/sudo",
            [
                "-n", "-u", roots.platform.serviceUser, "--",
                packagePayload.appendingPathComponent("bin/tractanda-setup").path,
                "--configure-stopped-bundled-embedding", receipt.store,
                try encoder.encode(previous).base64EncodedString(),
                try encoder.encode(candidate).base64EncodedString(),
            ], environment: [:])
        guard result.status == 0, try semanticConfigurationSnapshot(receipt) == candidate else {
            throw SetupError("Could not verify the stopped bundled runtime configuration.")
        }
        receipt.embeddingConfigured = true
        receipt.embeddingPreviousConfiguration = nil
    }
}
