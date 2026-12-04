import TractandaCore

extension BundleManifest {
    func document(for profile: DocumentModelProfile) -> DocumentExtractionPayload? {
        profile == .granite258M ? documentExtraction : documentProfiles?[profile.rawValue]
    }

    func selectedDocument(
        _ requested: DocumentModelProfile?, preserving receipt: InstallationReceipt?, digest: String? = nil
    ) throws -> DocumentExtractionPayload? {
        if let requested {
            guard let selected = document(for: requested) else {
                throw SetupError("This release does not provide document profile \(requested.rawValue).")
            }
            return selected
        }
        guard let receipt else { return document(for: .granite500mV2) ?? documentExtraction }
        guard let previous = receipt.documentExtraction else {
            // A legacy installer could write its first receipt before recording the bundle's 258M
            // payload. Resume that exact bundle only while no store has been initialized.
            if receipt.state == .preparing, !receipt.initialized, receipt.manifestSHA256 == digest {
                return documentExtraction
            }
            return nil
        }
        guard let profile = previous.modelProfile, let selected = document(for: profile),
            try selected.identity.storedSemanticProfile() == previous.identity.storedSemanticProfile()
        else {
            throw SetupError("This release cannot preserve the configured document profile.")
        }
        return selected
    }

    func containsDocumentSelection(_ selection: DocumentExtractionPayload?) -> Bool {
        guard let selection else { return true }
        guard let profile = selection.modelProfile else { return false }
        return document(for: profile) == selection
    }

    func validateDocumentProfiles(historical: Bool) throws {
        guard let documentProfiles else { return }
        let alternates = DocumentModelProfile.allCases.filter(\.isDocLang)
        guard Set(documentProfiles.keys) == Set(alternates.map(\.rawValue)),
            let legacy = documentExtraction, legacy.modelProfile == .granite258M,
            let source = legacy.runtimeSource, modelProvisioningManifestPath != nil,
            historical || source.runtimeCodeSHA256 == DocumentConverterIdentity.graniteV2RuntimeCodeSHA256
        else {
            throw SetupError("The multi-profile document release requires the complete shared model catalog.")
        }
        for profile in alternates {
            guard let alternate = documentProfiles[profile.rawValue],
                alternate.modelProfile == profile, alternate.sharesExecution(of: legacy)
            else {
                throw SetupError("Document profiles must share one admitted converter and execution source.")
            }
            if historical {
                // The inspected historical payload has its own receipt-bound inventory.
                try alternate.validateSourceIdentity()
            } else {
                try alternate.validatePlatform(platform: platform, arch: arch)
                try alternate.validate(files: files, provisioned: true)
            }
        }
    }
}

extension DocumentExtractionPayload {
    static let executableName = "tractanda-document-converter"
    static let isolatedMacPath = "libexec/tractanda/documents/" + executableName

    var modelProfile: DocumentModelProfile? {
        DocumentModelProfile.allCases.first {
            identity.model == $0.modelRepository && identity.modelRevision == $0.modelRevision
        }
    }

    /// Alternate profiles use the same executable and runtime custody as the compatibility baseline.
    func sharesExecution(of legacy: Self) -> Bool {
        runtimeSource != nil && runtimeSource == legacy.runtimeSource
            && runtimeRepository == legacy.runtimeRepository
            && identity.runtimeRevision == legacy.identity.runtimeRevision
            && converterPath == legacy.converterPath && workerProtocol == legacy.workerProtocol
            && (legacy.workerPoolProtocol == nil || workerPoolProtocol == legacy.workerPoolProtocol)
            && noticePaths == legacy.noticePaths
    }

    static func converterName(profile: DocumentModelProfile, platform: String) -> String {
        if profile.isDocLang {
            return platform == "linux"
                ? "tractanda.docling-native.v5-granite-doclang-linux-fp32"
                : "tractanda.docling-native.v5-granite-doclang"
        }
        return platform == "linux"
            ? DocumentConverterIdentity.linuxFP32Converter
            : DocumentConverterIdentity.sharedSourceConverter
    }

    static func converterPath(for identity: DocumentConverterIdentity) -> String {
        let isMultiProfileMac =
            identity.runtimeRevision == DocumentConverterIdentity.graniteV2RuntimeCodeSHA256
            && [
                DocumentConverterIdentity.sharedSourceConverter,
                converterName(profile: .granite500mV2, platform: "macos"),
            ].contains(identity.converter)
        return isMultiProfileMac ? isolatedMacPath : "bin/" + executableName
    }

    static func assetManifest(for profile: DocumentModelProfile) -> (name: String, sha256: String) {
        switch profile {
        case .granite258M:
            ("ModelAssets.json", Self.pinned.modelManifestSHA256)
        case .granite500mV2:
            ("DocLang500MAssets.json", "9437643053b1706fae1c787144da6fd6a18a7632d445578f1917d7551914ab6e")
        case .granite2bV2:
            ("DocLang2BAssets.json", "513de0692055fe75a49237a1853123bebec507fb565176d08c7b8bd0dc0eabcc")
        }
    }

    static func requiredAssets(for profile: DocumentModelProfile) -> Set<String> {
        if profile.isDocLang {
            return [
                "chat_template.jinja", "config.json", "generation_config.json", "model.safetensors",
                "processor_config.json", "tokenizer.json", "tokenizer_config.json",
            ]
        }
        return assetNames
    }

    static func matchesCompatibilityBaseline(_ selected: Self?, baseline: Self?) -> Bool {
        guard let selected else { return true }
        if selected.compatibilityTransport == baseline {
            return selected.workerPoolProtocol == nil
                || selected.workerPoolProtocol == "tractanda.native-document-pool.v1"
        }
        guard let baseline, selected.modelProfile?.isDocLang == true,
            selected.sharesExecution(of: baseline)
        else { return false }
        return (try? selected.validateSourceIdentity()) != nil
    }
}
