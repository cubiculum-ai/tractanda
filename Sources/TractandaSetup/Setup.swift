import CTractandaPlatform
import Crypto
import Foundation
import TractandaCore

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

private func asciiLetter(_ value: UInt8) -> Bool { (65...90).contains(value) || (97...122).contains(value) }
private func asciiDigit(_ value: UInt8) -> Bool { (48...57).contains(value) }
private func asciiHex(_ value: UInt8) -> Bool {
    asciiDigit(value) || (65...70).contains(value) || (97...102).contains(value)
}
private func validAccountName(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 128
        && name.utf8.allSatisfy { asciiLetter($0) || asciiDigit($0) || "-_.".utf8.contains($0) }
}

public struct SetupError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The only accepted release description. It is deliberately data-only: a bundle cannot ask the
/// installer to run an arbitrary recipe.
public struct BundleManifest: Codable, Equatable, Sendable {
    public static let profile = "tractanda.bundle.v1"
    public struct File: Codable, Equatable, Sendable {
        public let path: String
        public let sha256: String
        public let size: UInt64
        public let mode: UInt16
        public init(path: String, sha256: String, size: UInt64, mode: UInt16) {
            self.path = path
            self.sha256 = sha256
            self.size = size
            self.mode = mode
        }
    }
    public let profile: String
    public let version: String
    public let platform: String
    public let arch: String
    public let linuxBuildOS: LinuxBuildBaseline?
    public let files: [File]
    public let embedding: EmbeddingPayload?
    public let documentExtraction: DocumentExtractionPayload?
    /// Alternate producers stay in the full manifest; the package transport retains 258M.
    public let documentProfiles: [String: DocumentExtractionPayload]?
    public let modelProvisioningManifestPath: String?
    public let modelProvisioningManifestSHA256: String?
    public let canonicalFormats: CanonicalFormatSupport?
    public init(
        profile: String = Self.profile, version: String, platform: String, arch: String, files: [File],
        embedding: EmbeddingPayload? = nil, documentExtraction: DocumentExtractionPayload? = nil,
        canonicalFormats: CanonicalFormatSupport? = nil,
        modelProvisioningManifestPath: String? = nil, modelProvisioningManifestSHA256: String? = nil,
        linuxBuildOS: LinuxBuildBaseline? = nil,
        documentProfiles: [String: DocumentExtractionPayload]? = nil
    ) {
        self.profile = profile
        self.version = version
        self.platform = platform
        self.arch = arch
        self.linuxBuildOS = linuxBuildOS
        self.files = files
        self.embedding = embedding
        self.documentExtraction = documentExtraction
        self.documentProfiles = documentProfiles
        self.modelProvisioningManifestPath = modelProvisioningManifestPath
        self.modelProvisioningManifestSHA256 = modelProvisioningManifestSHA256
        self.canonicalFormats = canonicalFormats
    }

    public func validate() throws {
        try validateDocumentForCurrentRelease()
    }

    /// For a separately receipt-anchored installed package, verify its own historical
    /// descriptor and inventory. This never admits a candidate for execution.
    func validateHistoricalInstalledLinux() throws {
        guard platform == "linux" else { throw SetupError("Historical package must be Linux.") }
        try validateManifest(as: .historicalInstalled)
    }

    /// Finite .17-family upgrade sources; the caller must separately prove an immutable Mac
    /// release's exact protected installation receipt and complete inventory.
    func validateHistoricalLayout17Original() throws {
        guard platform == "macos",
            version == SetupLayout17Release.source || version == SetupLayout17Release.first
        else {
            throw SetupError(
                "Historical .17-family source must be the exact owned macOS .16.2 or .17 release.")
        }
        try validateManifest(as: .historicalInstalled)
    }

    private func validateDocumentForCurrentRelease() throws {
        try validateManifest(as: .current)
    }

    private enum ManifestValidation { case current, historicalInstalled }

    private func validateManifest(as validation: ManifestValidation) throws {
        guard profile == Self.profile, !version.isEmpty, version.utf8.count <= 80,
            version.utf8.allSatisfy({ asciiLetter($0) || asciiDigit($0) || ".-_+".utf8.contains($0) })
        else { throw SetupError("Bundle version is invalid.") }
        guard ["macos", "linux"].contains(platform), ["arm64", "x86_64"].contains(arch), files.count <= 20_000
        else {
            throw SetupError("Bundle platform, architecture, or file count is invalid.")
        }
        guard platform == "linux" || linuxBuildOS == nil else {
            throw SetupError("Only Linux bundles declare a Linux build baseline.")
        }
        var names = Set<String>()
        for file in files {
            try Self.validateRelativePath(file.path)
            guard names.insert(file.path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                file.sha256.count == 64,
                file.sha256.utf8.allSatisfy(asciiHex), file.mode & ~0o777 == 0, file.mode & 0o022 == 0,
                file.size <= 8 * 1024 * 1024 * 1024
            else {
                throw SetupError("Bundle file entry is invalid: \(file.path)")
            }
        }
        let required = ["bin/tractanda", "bin/tractanda-tui", "bin/tractanda-mcp", "bin/tractanda-setup"]
        guard required.allSatisfy({ name in files.contains { $0.path == name && $0.mode & 0o111 != 0 } })
        else { throw SetupError("Bundle is missing a required executable.") }
        if SetupLayout17Release.upgrade(for: version) != nil,
            !files.contains(where: {
                $0.path == "bin/tractanda-layout17" && $0.mode & 0o111 != 0
            })
        {
            throw SetupError("The .17 migration bridge executable is mandatory in .17 bundles.")
        }
        if platform == "linux" && !names.contains("bin/tractanda-auth-helper") {
            throw SetupError("Linux bundle is missing bin/tractanda-auth-helper.")
        }
        for directory in ["lib/", "templates/", "docs/", "licenses/"] {
            guard names.contains(where: { $0.hasPrefix(directory) }) else {
                throw SetupError("Bundle is missing required \(directory) content.")
            }
        }
        guard
            files.contains(where: {
                $0.path.hasPrefix("bin/Tractanda_TractandaWeb.bundle/")
                    || $0.path.hasPrefix("bin/Tractanda_TractandaWeb.resources/")
            })
        else {
            throw SetupError("Bundle is missing the Tractanda web resource bundle.")
        }
        try canonicalFormats?.validate()
        if let canonicalFormats {
            _ = try SetupCanonicalPublishing.initialPackageSupport(canonicalFormats, version: version)
        } else if version == SetupDocTagsPackageTransition.target {
            throw SetupError("The frozen .22 package requires explicit DocTags compatibility metadata.")
        }
        guard (modelProvisioningManifestPath == nil) == (modelProvisioningManifestSHA256 == nil) else {
            throw SetupError("Model provisioning descriptor is incomplete.")
        }
        if let path = modelProvisioningManifestPath, let hash = modelProvisioningManifestSHA256 {
            guard path == "models/manifest.json", hash.count == 64, hash.utf8.allSatisfy(asciiHex),
                files.contains(where: { $0.path == path && $0.sha256 == hash && $0.size <= 1024 * 1024 })
            else {
                throw SetupError("Model provisioning manifest must be digest-bound release data.")
            }
        }
        if validation == .current {
            try embedding?.runtimeSource?.requireAdmission(
                component: "embeddings", platform: platform, arch: arch)
        }
        try embedding?.validate(files: files, provisioned: modelProvisioningManifestPath != nil)
        if let documentExtraction {
            guard documentExtraction.modelProfile == .granite258M else {
                throw SetupError("The package document compatibility baseline must be 258M.")
            }
            switch validation {
            case .historicalInstalled:
                // A prior receipt-bound package need not match today's executable recipe.
                // Its metadata remains data-only, bounded, and backed by its own inventory.
                try documentExtraction.identity.validate()
                let paths =
                    [
                        documentExtraction.converterPath, documentExtraction.modelManifestPath,
                        documentExtraction.runtimePatchManifestPath, documentExtraction.runtimePatchPath,
                    ].compactMap { $0 }
                    + documentExtraction.noticePaths
                    + [documentExtraction.runtimeSource?.sourceManifestPath].compactMap { $0 }
                for path in paths { try Self.validateRelativePath(path) }
                guard !documentExtraction.workerProtocol.isEmpty,
                    documentExtraction.workerProtocol.utf8.count <= 128,
                    documentExtraction.workerPoolProtocol.map({ !$0.isEmpty && $0.utf8.count <= 128 })
                        ?? true,
                    !documentExtraction.runtimeRepository.isEmpty,
                    documentExtraction.runtimeRepository.utf8.count <= 256,
                    documentExtraction.runtimeSource != nil
                        || (documentExtraction.runtimePatchIdentifier.map {
                            !$0.isEmpty && $0.utf8.count <= 128
                        } ?? false),
                    documentExtraction.noticePaths.count <= 128,
                    [
                        documentExtraction.modelManifestSHA256, documentExtraction.runtimePatchManifestSHA256,
                        documentExtraction.runtimePatchSHA256,
                    ].compactMap({ $0 }).allSatisfy({
                        $0.utf8.count == 64 && $0.utf8.allSatisfy(asciiHex)
                    }),
                    paths.allSatisfy({ path in files.contains(where: { $0.path == path }) }),
                    files.contains(where: {
                        $0.path == documentExtraction.converterPath && $0.mode & 0o111 != 0
                    })
                else { throw SetupError("Historical installed document descriptor is invalid.") }
                try Self.validateRelativePath(documentExtraction.modelDirectory)
            case .current:
                // Historical Linux manifests omitted the baseline and were built on Debian 13.
                try documentExtraction.validatePlatform(
                    platform: platform, arch: arch, linuxBuildOS: linuxBuildOS ?? .debian13)
                try documentExtraction.validate(
                    files: files, provisioned: modelProvisioningManifestPath != nil)
            }
        } else if files.contains(where: {
            $0.path == "bin/" + DocumentExtractionPayload.executableName
                || $0.path == DocumentExtractionPayload.isolatedMacPath
        }) {
            throw SetupError("Document payload requires its complete descriptor.")
        }
        try validateDocumentProfiles(historical: validation == .historicalInstalled)
        for profile in DocumentModelProfile.allCases where document(for: profile) == nil {
            if names.contains(where: { $0.hasPrefix("models/" + profile.artifactIdentifier + "/") }) {
                throw SetupError("Document model inventory requires its complete descriptor.")
            }
        }
    }

    static func validateRelativePath(_ path: String) throws {
        guard !path.isEmpty, path.utf8.count <= 1_024, !path.hasPrefix("/"),
            !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                $0.isEmpty || $0 == "." || $0 == ".."
            }),
            !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { throw SetupError("Bundle paths must be safe relative paths: \(path.debugDescription)") }
    }
}

public enum SetupPlatform: String, Codable, Sendable {
    case macos, linux
    public static var host: SetupPlatform {
        #if os(macOS)
            .macos
        #else
            .linux
        #endif
    }
    public var serviceUser: String { "daemon" }
}

/// Root locations are explicit so fixtures never touch host data. Callers may change only data
/// and index roots; software/configuration roots remain platform-owned.
public struct SetupRoots: Sendable {
    public let platform: SetupPlatform
    public let software: URL
    public let configuration: URL
    public let launchDefinitions: URL
    public let runtime: URL
    public let data: URL
    public let indexes: URL
    public let commands: URL
    public let installation: URL
    public let work: URL
    public let logs: URL
    public let models: URL
    public init(
        platform: SetupPlatform = .host, software: URL? = nil, configuration: URL? = nil,
        launchDefinitions: URL? = nil, runtime: URL? = nil, data: URL? = nil, indexes: URL? = nil,
        commands: URL? = nil, installation: URL? = nil, work: URL? = nil, logs: URL? = nil, models: URL? = nil
    ) {
        self.platform = platform
        self.commands =
            commands
            ?? URL(fileURLWithPath: platform == .linux ? "/usr/bin" : "/usr/local/bin", isDirectory: true)
        switch platform {
        case .macos:
            self.software =
                software
                ?? URL(
                    fileURLWithPath: "/Library/Tractanda/Software", isDirectory: true)
            self.configuration =
                configuration
                ?? URL(
                    fileURLWithPath: "/Library/Tractanda/Configuration", isDirectory: true)
            self.launchDefinitions =
                launchDefinitions ?? URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true)
            self.runtime =
                runtime
                ?? URL(
                    fileURLWithPath: "/private/var/run/tractanda",
                    isDirectory: true)
            self.data =
                data ?? URL(fileURLWithPath: "/Library/Tractanda/Stores", isDirectory: true)
            self.indexes =
                indexes
                ?? URL(
                    fileURLWithPath: "/Library/Tractanda/StoreIndices",
                    isDirectory: true)
        case .linux:
            self.software = software ?? URL(fileURLWithPath: "/opt/tractanda", isDirectory: true)
            self.configuration =
                configuration ?? URL(fileURLWithPath: "/opt/tractanda/etc/tractanda", isDirectory: true)
            self.launchDefinitions =
                launchDefinitions ?? URL(fileURLWithPath: "/etc/systemd/system", isDirectory: true)
            self.runtime = runtime ?? URL(fileURLWithPath: "/run/tractanda", isDirectory: true)
            self.data =
                data ?? URL(fileURLWithPath: "/opt/tractanda/var/lib/tractanda/Stores", isDirectory: true)
            self.indexes =
                indexes
                ?? URL(fileURLWithPath: "/opt/tractanda/var/lib/tractanda/StoreIndices", isDirectory: true)
        }
        // Injected configuration roots retain isolated fixture state; host defaults use the
        // distinct persistent, working and logging roots selected by the administrator.
        self.installation =
            installation
            ?? (configuration != nil
                ? self.configuration
                : URL(
                    fileURLWithPath:
                        platform == .macos
                        ? "/Library/Tractanda/Installation" : "/opt/tractanda/var/lib/tractanda/Installation",
                    isDirectory: true))
        self.work =
            work
            ?? (configuration != nil
                ? self.configuration.appendingPathComponent("document-state")
                : URL(
                    fileURLWithPath:
                        platform == .macos
                        ? "/Library/Tractanda/Work" : "/opt/tractanda/var/lib/tractanda/Work",
                    isDirectory: true))
        self.models =
            models
            ?? (configuration != nil
                ? self.configuration.appendingPathComponent("models")
                : URL(
                    fileURLWithPath:
                        platform == .macos
                        ? "/Library/Tractanda/Models" : "/opt/tractanda/var/lib/tractanda/Models",
                    isDirectory: true))
        self.logs =
            logs
            ?? (configuration != nil
                ? self.configuration.appendingPathComponent("logs")
                : URL(
                    fileURLWithPath:
                        platform == .macos ? "/Library/Logs/Tractanda" : "/var/log/tractanda",
                    isDirectory: true))
    }
}

public struct ProcessResult: Equatable, Sendable {
    public let status: Int32
    public let output: String
    public init(status: Int32, output: String = "") {
        self.status = status
        self.output = output
    }
}

public protocol SetupProcessRunning: Sendable {
    func runStartup(_ executable: String, _ arguments: [String], environment: [String: String]) throws
        -> ProcessResult
    func run(_ executable: String, _ arguments: [String], environment: [String: String]) throws
        -> ProcessResult
}

extension SetupProcessRunning {
    public func runStartup(_ executable: String, _ arguments: [String], environment: [String: String]) throws
        -> ProcessResult
    {
        try run(executable, arguments, environment: environment)
    }
}

public struct SetupOptions: Equatable, Sendable {
    public enum Mode: String, Sendable { case empty, sample }
    public enum StoreSelection: Equatable, Sendable {
        case unconfigured
        case standalone
        case freshPersonalTarget(storeID: String)
        case prepared(storeID: String, replicaID: String)
    }
    public let storeSelection: StoreSelection
    public enum PeerRuntimeAction: Equatable, Sendable {
        case preserve
        case replace(URL)
        case disable
        case outboundOnly
    }
    public let peerRuntime: PeerRuntimeAction
    public let newInstanceOnly: Bool
    public let name: String
    public let owner: String?
    public let mode: Mode
    public let port: Int
    public let bundle: URL
    public let uuidNode: String?
    public let documentProfile: DocumentModelProfile?
    public init(
        name: String = "default", owner: String? = nil, mode: Mode = .empty, port: Int = 48_728,
        bundle: URL, uuidNode: String? = nil, peerRuntime: PeerRuntimeAction = .preserve,
        storeSelection: StoreSelection = .unconfigured, newInstanceOnly: Bool = false,
        documentProfile: DocumentModelProfile? = nil
    ) {
        self.name = name
        self.owner = owner
        self.mode = mode
        self.port = port
        self.bundle = bundle
        self.uuidNode = uuidNode
        self.peerRuntime = peerRuntime
        self.storeSelection = storeSelection
        self.newInstanceOnly = newInstanceOnly
        self.documentProfile = documentProfile
    }
    func validate() throws {
        guard name.utf8.count <= 32, !name.isEmpty,
            name.utf8.allSatisfy({ asciiLetter($0) || asciiDigit($0) || $0 == 45 }),
            name.first != "-", name.last != "-", (1...65_535).contains(port)
        else {
            throw SetupError("Instance name or port is invalid.")
        }
        if let owner, !validAccountName(owner) { throw SetupError("Account name is invalid.") }
        if newInstanceOnly {
            guard case .freshPersonalTarget = storeSelection, peerRuntime == .outboundOnly else {
                throw SetupError(
                    "New-instance-only preparation requires a fresh personal target and outbound peer policy."
                )
            }
        }
        if peerRuntime == .outboundOnly {
            guard newInstanceOnly, case .freshPersonalTarget = storeSelection else {
                throw SetupError("Outbound join policy is available only for a new personal target.")
            }
        }
        if case .freshPersonalTarget(let storeID) = storeSelection {
            guard mode == .empty, let uuid = UUID(uuidString: storeID),
                uuid.version1Components != nil, uuid.uuidString.lowercased() == storeID
            else {
                throw SetupError(
                    "Fresh personal target requires a canonical UUIDv1 store pin and empty mode.")
            }
        }
        if case .prepared(let storeID, let replicaID) = storeSelection {
            guard mode != .sample, storeID != replicaID,
                [storeID, replicaID].allSatisfy({ value in
                    guard let uuid = UUID(uuidString: value) else { return false }
                    return uuid.version1Components != nil && uuid.uuidString.lowercased() == value
                })
            else {
                throw SetupError(
                    "Prepared adoption requires distinct canonical UUIDv1 store/replica pins and cannot seed sample content."
                )
            }
        }
        if let uuidNode {
            let compact = uuidNode.replacingOccurrences(of: ":", with: "")
            guard compact.count == 12, compact.utf8.allSatisfy(asciiHex) else {
                throw SetupError("UUID node override must be a host MAC address.")
            }
        }
    }
}

public struct SetupPlan: Codable, Equatable, Sendable {
    public let instance: String
    public let store: String
    public let indexDirectory: String
    public let socket: String
    public let definition: String
    public let executable: String
    public let documentProfile: DocumentModelProfile?
    public let actions: [String]
}

/// A pinned, data-only document payload. The ordinary file inventory remains authoritative.
public struct DocumentExtractionPayload: Codable, Equatable, Sendable {
    public let converterPath: String
    public let identity: DocumentConverterIdentity
    public let workerProtocol: String
    /// Absent only in historical receipt-bound packages.
    public let workerPoolProtocol: String?
    public let modelDirectory: String
    public let modelManifestPath: String
    public let modelManifestSHA256: String
    public let runtimeRepository: String
    public let runtimePatchManifestPath: String?
    public let runtimePatchManifestSHA256: String?
    public let runtimePatchIdentifier: String?
    public let runtimePatchPath: String?
    public let runtimePatchSHA256: String?
    public let noticePaths: [String]
    public var runtimeSource: RuntimeSourcePayload? = nil

    private enum HistoricalLinuxArchitecture: String {
        case amd64 = "x86_64"
        case arm64
    }

    /// This published poc.20 wire identity is independent of current SDK defaults.
    private static func historicalIdentity(converterSuffix: String = "") -> DocumentConverterIdentity {
        let json = """
            {
              "converter": "tractanda.docling-native.v2-idefics3-gelu-f32\(converterSuffix)",
              "model": "ibm-granite/granite-docling-258M-mlx",
              "modelRevision": "a8b999991fe8c521a0cec749973414eaaf823731",
              "runtimeRevision": "61a4b20d4ad01b10466e8fc94c50402a9f994430",
              "preprocessing": "opaque-rgb-content-crop-hf4561-pillow123-grid-v2",
              "parser": "doctags-strict-v1"
            }
            """
        // The document and every possible suffix are compiled literals.
        return try! JSONDecoder().decode(DocumentConverterIdentity.self, from: Data(json.utf8))
    }

    private static func historicalLinuxIdentity(
        arch: HistoricalLinuxArchitecture, linuxBuildOS: LinuxBuildBaseline
    ) -> DocumentConverterIdentity {
        let digest: String
        switch (linuxBuildOS, arch) {
        case (.debian13, .amd64):
            digest = "4d5b73350265f8c8d00fd14c84bb52865a218113ecf4407d500c021e55cc5f44"
        case (.debian13, .arm64):
            digest = "fc12ebc137327bb8a9cecabde2a8334cbadc8ab132f2af59eaad53e73a6ed814"
        case (.kaliRolling, .amd64):
            digest = "40a8cdf0183c964537ab76eeaecdc859c7f05803671adf7d81257b559f338a31"
        case (.kaliRolling, .arm64):
            digest = "f192ea147689436fa83fbdf51f48b132c60a38b41c699e8ca5ef9fe2b92bfca2"
        }
        return historicalIdentity(converterSuffix: "+linux-raster." + digest)
    }

    private static let hostHistoricalIdentity: DocumentConverterIdentity = {
        #if os(Linux) && arch(x86_64)
            historicalLinuxIdentity(arch: .amd64, linuxBuildOS: .compiled)
        #elseif os(Linux) && arch(arm64)
            historicalLinuxIdentity(arch: .arm64, linuxBuildOS: .compiled)
        #else
            historicalIdentity()
        #endif
    }()
    public static let pinned = descriptor(identity: hostHistoricalIdentity)
    static let legacyPinned = descriptor(identity: hostHistoricalIdentity, workerPoolProtocol: nil)
    var supportedReceipt: Bool {
        if let source = runtimeSource {
            do {
                try source.requireAdmission(component: "documents")
                try validateSourceIdentity()
                return true
            } catch { return false }
        }
        return self == .pinned || self == .legacyPinned
    }

    private static func descriptor(
        identity: DocumentConverterIdentity,
        workerPoolProtocol: String? = "tractanda.native-document-pool.v1"
    ) -> Self {
        Self(
            converterPath: "bin/tractanda-document-converter", identity: identity,
            workerProtocol: "tractanda.native-document-worker.v1", workerPoolProtocol: workerPoolProtocol,
            modelDirectory: "models/granite-docling-258m-mlx",
            modelManifestPath: "licenses/Docling/ModelAssets.json",
            modelManifestSHA256: "64894c93726b0b76d2eb5c20f001c61d6fc2eea1ef848b23773ba60cae9e00ef",
            runtimeRepository: "osaurus-ai/vmlx-swift",
            runtimePatchManifestPath: "licenses/Docling/runtime-patches.json",
            runtimePatchManifestSHA256: "732b8d020e258b8ab5de5875f53bc3756143b089d9a1d7619f311ccbe4674635",
            runtimePatchIdentifier: "idefics3-vision-gelu-f32-v1",
            runtimePatchPath: "licenses/Docling/vmlx-61a4b20-idefics3-gelu-f32.patch",
            runtimePatchSHA256: "4b45ae94cd5a9a2545025cf5165cd9e617f3c30c5a7b02e236c036ee943b9321",
            noticePaths: [
                "licenses/Docling/Granite-Docling-LICENSE",
                "licenses/Docling/Granite-Docling-MODEL-NOTICE.md", "licenses/Docling/Pillow-LICENSE",
                "licenses/optional-embedding-host/vmlx-swift/LICENSE",
                "licenses/optional-embedding-host/vmlx-swift/ACKNOWLEDGMENTS.md",
            ])
    }

    func validatePlatform(
        platform: String, arch: String, linuxBuildOS: LinuxBuildBaseline = .debian13
    ) throws {
        if let source = runtimeSource {
            try source.requireAdmission(component: "documents", platform: platform, arch: arch)
            guard let profile = modelProfile,
                identity.converter == Self.converterName(profile: profile, platform: platform)
            else {
                throw SetupError("The document converter does not match the platform's execution profile.")
            }
            try validateSourceIdentity()
            return
        }
        let expected: DocumentConverterIdentity?
        if platform == "macos", arch == "arm64" {
            expected = Self.historicalIdentity()
        } else if platform == "linux", let arch = HistoricalLinuxArchitecture(rawValue: arch) {
            expected = Self.historicalLinuxIdentity(arch: arch, linuxBuildOS: linuxBuildOS)
        } else {
            expected = nil
        }
        guard identity == expected else {
            throw SetupError(
                "Document payload is not the finite legacy profile for its platform/architecture/baseline.")
        }
        try identity.validate()
    }

    func validateSourceIdentity() throws {
        guard let profile = modelProfile, let source = runtimeSource, runtimePatchManifestPath == nil,
            runtimePatchManifestSHA256 == nil, runtimePatchIdentifier == nil,
            runtimePatchPath == nil, runtimePatchSHA256 == nil,
            identity.runtimeRevision == source.runtimeCodeSHA256,
            ["macos", "linux"].contains(where: {
                identity.converter == Self.converterName(profile: profile, platform: $0)
            }),
            identity.preprocessing == profile.identity.preprocessing,
            identity.parser == profile.identity.parser,
            converterPath == Self.converterPath(for: identity),
            workerProtocol == "tractanda.native-document-worker.v1",
            workerPoolProtocol == "tractanda.native-document-pool.v1",
            modelDirectory == "models/" + profile.artifactIdentifier,
            modelManifestPath == "licenses/Docling/" + Self.assetManifest(for: profile).name,
            modelManifestSHA256 == Self.assetManifest(for: profile).sha256,
            [
                "local-shared", "https://github.com/cubiculum-ai/vmlx-swift.git",
                "https://github.com/osaurus-ai/vmlx-swift.git",
            ].contains(runtimeRepository),
            noticePaths == Self.pinned.noticePaths
        else { throw SetupError("Unsupported selected-source document model or provenance descriptor.") }
        try identity.validate()
    }

    static let assetNames: Set<String> = [
        "README.md", "config.json", "preprocessor_config.json", "processor_config.json",
        "chat_template.jinja", "generation_config.json", "tokenizer.json", "tokenizer_config.json",
        "special_tokens_map.json", "added_tokens.json", "merges.txt", "vocab.json",
        "model.safetensors.index.json", "model.safetensors",
    ]

    func validate(files: [BundleManifest.File], provisioned: Bool = false) throws {
        try identity.validate()
        if let source = runtimeSource {
            try source.validate(files: files)
            try source.requireAdmission(component: "documents")
            try validateSourceIdentity()
        } else if self != Self.descriptor(identity: identity) {
            throw SetupError("Unsupported document payload descriptor.")
        }
        guard Set(files.map(\.path)).count == files.count else {
            throw SetupError("Duplicate document inventory paths.")
        }
        let entries = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        let linuxPrefix = "tractanda.docling-native.v2-idefics3-gelu-f32+linux-raster."
        if identity.converter.hasPrefix(linuxPrefix) {
            let digest = String(identity.converter.dropFirst(linuxPrefix.count))
            guard entries["lib/tractanda/document-native-closure.json"]?.sha256 == digest,
                entries["lib/tractanda/document-native/libtractanda_docling_pdf.so.1"] != nil,
                entries["lib/tractanda/document-native/libtractanda_docling_images.so.1"] != nil
            else {
                throw SetupError(
                    "Linux document payload is missing its exact native closure or private providers.")
            }
        }
        let converterParent = converterPath.split(separator: "/").dropLast().joined(separator: "/")
        let resource = converterParent + "/TractandaDocuments_TractandaDocumentConverter."
        guard let profile = modelProfile, let converter = entries[converterPath], converter.mode & 0o111 != 0,
            entries[modelManifestPath]?.sha256 == modelManifestSHA256,
            runtimeSource != nil
                || (runtimePatchManifestPath.flatMap { entries[$0]?.sha256 } == runtimePatchManifestSHA256
                    && runtimePatchPath.flatMap { entries[$0]?.sha256 } == runtimePatchSHA256),
            noticePaths.allSatisfy({ entries[$0] != nil }),
            ["bundle", "bundle/Contents/Resources", "resources"].contains(where: {
                let path = resource + $0 + "/" + Self.assetManifest(for: profile).name
                return entries[path]?.sha256 == modelManifestSHA256
            })
        else { throw SetupError("Document payload is missing its converter, resources, or pinned notices.") }
        let prefix = modelDirectory + "/"
        let names = Set(
            files.filter { $0.path.hasPrefix(prefix) }.map { String($0.path.dropFirst(prefix.count)) })
        guard names == Self.requiredAssets(for: profile) || (provisioned && names.isEmpty) else {
            throw SetupError("Document model must contain exactly the pinned assets.")
        }
    }
}
