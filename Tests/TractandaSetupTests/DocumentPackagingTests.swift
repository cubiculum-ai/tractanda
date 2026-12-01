import Crypto
import Foundation
import TractandaCore
import XCTest

@testable import TractandaSetup

#if canImport(Darwin)
    import Darwin
#endif

final class DocumentPackagingTests: XCTestCase {
    private func inventory(_ pinned: DocumentExtractionPayload = .pinned) throws -> [BundleManifest.File] {
        var records: [BundleManifest.File] = []
        for path in [pinned.converterPath] + pinned.noticePaths {
            records.append(
                .init(
                    path: path, sha256: String(repeating: "1", count: 64), size: 10,
                    mode: path == pinned.converterPath ? 0o755 : 0o644))
        }
        for (path, hash) in [
            (pinned.modelManifestPath, pinned.modelManifestSHA256),
            (pinned.runtimePatchManifestPath, pinned.runtimePatchManifestSHA256),
            (pinned.runtimePatchPath, pinned.runtimePatchSHA256),
            (
                "bin/TractandaDocuments_TractandaDocumentConverter.bundle/ModelAssets.json",
                pinned.modelManifestSHA256
            ),
        ] {
            records.append(
                .init(path: try XCTUnwrap(path), sha256: try XCTUnwrap(hash), size: 100, mode: 0o644))
        }
        for name in DocumentExtractionPayload.assetNames {
            records.append(
                .init(
                    path: pinned.modelDirectory + "/" + name,
                    sha256: String(repeating: "2", count: 64), size: 10, mode: 0o644))
        }
        let prefix = "tractanda.docling-native.v2-idefics3-gelu-f32+linux-raster."
        if pinned.identity.converter.hasPrefix(prefix) {
            records.append(
                .init(
                    path: "lib/tractanda/document-native-closure.json",
                    sha256: String(pinned.identity.converter.dropFirst(prefix.count)), size: 100, mode: 0o644)
            )
            for provider in ["pdf", "images"] {
                records.append(
                    .init(
                        path: "lib/tractanda/document-native/libtractanda_docling_" + provider + ".so.1",
                        sha256: String(repeating: "3", count: 64), size: 100, mode: 0o755))
            }
        }
        return records
    }

    func testPinnedDescriptorRequiresExactAssetsAndResourceIdentity() throws {
        let records = try inventory()
        XCTAssertNoThrow(try DocumentExtractionPayload.pinned.validate(files: records))
        for missing in [
            "model.safetensors", "ModelAssets.json", "Pillow-LICENSE", "tractanda-document-converter",
        ] {
            XCTAssertThrowsError(
                try DocumentExtractionPayload.pinned.validate(
                    files: records.filter {
                        !$0.path.hasSuffix("/" + missing)
                    }))
        }
        var extra = records
        extra.append(
            .init(
                path: DocumentExtractionPayload.pinned.modelDirectory + "/extra",
                sha256: String(repeating: "2", count: 64), size: 1, mode: 0o644))
        XCTAssertThrowsError(try DocumentExtractionPayload.pinned.validate(files: extra))
    }

    func testDescriptorRejectsChangedProtocolAndManifestHash() throws {
        let bytes = try JSONEncoder().encode(DocumentExtractionPayload.pinned)
        for (field, value) in [
            ("workerProtocol", "invented-protocol"),
            ("workerPoolProtocol", "invented-pool"),
            ("modelManifestSHA256", String(repeating: "0", count: 64)),
        ] {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            json[field] = value
            let payload = try JSONDecoder().decode(
                DocumentExtractionPayload.self,
                from: JSONSerialization.data(withJSONObject: json))
            XCTAssertThrowsError(try payload.validate(files: inventory()))
        }
    }

    func testLegacyPoolFieldIsReceiptOnly() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(DocumentExtractionPayload.pinned))
                as? [String: Any])
        object.removeValue(forKey: "workerPoolProtocol")
        let legacy = try JSONDecoder().decode(
            DocumentExtractionPayload.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy, .legacyPinned)
        XCTAssertTrue(legacy.supportedReceipt)
        XCTAssertThrowsError(try legacy.validate(files: inventory()))
        object["workerPoolProtocol"] = "unknown"
        let unknown = try JSONDecoder().decode(
            DocumentExtractionPayload.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(unknown.supportedReceipt)
        XCTAssertThrowsError(try unknown.validate(files: inventory()))
    }

    private func publishedIdentity(converter: String) -> [String: String] {
        [
            "converter": converter,
            "model": "ibm-granite/granite-docling-258M-mlx",
            "modelRevision": "a8b999991fe8c521a0cec749973414eaaf823731",
            "runtimeRevision": "61a4b20d4ad01b10466e8fc94c50402a9f994430",
            "preprocessing": "opaque-rgb-content-crop-hf4561-pillow123-grid-v2",
            "parser": "doctags-strict-v1",
        ]
    }

    func testPublishedMacDocumentProfileRequiresItsExactIdentity() throws {
        let identity = publishedIdentity(converter: "tractanda.docling-native.v2-idefics3-gelu-f32")
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(DocumentExtractionPayload.pinned)) as? [String: Any])
        object["identity"] = identity
        let payload = try JSONDecoder().decode(
            DocumentExtractionPayload.self,
            from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNoThrow(try payload.validatePlatform(platform: "macos", arch: "arm64"))
        XCTAssertNoThrow(try payload.validate(files: inventory(payload)))
        XCTAssertThrowsError(try payload.validatePlatform(platform: "macos", arch: "x86_64"))
        XCTAssertThrowsError(try payload.validatePlatform(platform: "linux", arch: "arm64"))
        for (field, replacement) in [
            ("converter", "alternate-converter"), ("model", "other/model"),
            ("modelRevision", String(repeating: "a", count: 40)),
            ("runtimeRevision", DocumentConverterIdentity.currentRuntimeCodeSHA256),
            ("preprocessing", "opaque-rgb2048-17tiles-v1"), ("parser", "unknown-parser"),
        ] {
            var changed = identity
            changed[field] = replacement
            object["identity"] = changed
            let mutated = try JSONDecoder().decode(
                DocumentExtractionPayload.self,
                from: JSONSerialization.data(withJSONObject: object))
            XCTAssertThrowsError(try mutated.validatePlatform(platform: "macos", arch: "arm64"), field)
        }
    }

    func testFiniteLinuxDocumentPlatformAndResources() throws {
        let published: [(String, LinuxBuildBaseline, String)] = [
            ("x86_64", .debian13, "4d5b73350265f8c8d00fd14c84bb52865a218113ecf4407d500c021e55cc5f44"),
            ("arm64", .debian13, "fc12ebc137327bb8a9cecabde2a8334cbadc8ab132f2af59eaad53e73a6ed814"),
            ("x86_64", .kaliRolling, "40a8cdf0183c964537ab76eeaecdc859c7f05803671adf7d81257b559f338a31"),
            ("arm64", .kaliRolling, "f192ea147689436fa83fbdf51f48b132c60a38b41c699e8ca5ef9fe2b92bfca2"),
        ]
        let prefix = "tractanda.docling-native.v2-idefics3-gelu-f32+linux-raster."
        for (arch, baseline, digest) in published {
            var object = try XCTUnwrap(
                JSONSerialization.jsonObject(
                    with: JSONEncoder().encode(DocumentExtractionPayload.pinned)) as? [String: Any])
            var identity = publishedIdentity(converter: prefix + digest)
            object["identity"] = identity
            let payload = try JSONDecoder().decode(
                DocumentExtractionPayload.self,
                from: JSONSerialization.data(withJSONObject: object))
            XCTAssertNoThrow(
                try payload.validatePlatform(platform: "linux", arch: arch, linuxBuildOS: baseline))
            if baseline == .debian13 {
                XCTAssertNoThrow(try payload.validatePlatform(platform: "linux", arch: arch))
            }
            let wrongBaseline: LinuxBuildBaseline = baseline == .debian13 ? .kaliRolling : .debian13
            XCTAssertThrowsError(
                try payload.validatePlatform(platform: "linux", arch: arch, linuxBuildOS: wrongBaseline))
            // Well-formed stored provenance cannot select a different active runtime.
            var otherIdentity = identity
            otherIdentity["runtimeRevision"] = String(repeating: "a", count: 40)
            var otherObject = object
            otherObject["identity"] = otherIdentity
            let otherRuntime = try JSONDecoder().decode(
                DocumentExtractionPayload.self,
                from: JSONSerialization.data(withJSONObject: otherObject))
            XCTAssertNoThrow(try otherRuntime.identity.validate())
            XCTAssertThrowsError(
                try otherRuntime.validatePlatform(platform: "linux", arch: arch, linuxBuildOS: baseline))
            XCTAssertThrowsError(try payload.validatePlatform(platform: "macos", arch: "arm64"))
            XCTAssertThrowsError(try payload.validatePlatform(platform: "linux", arch: "riscv64"))
            let wrongArch = arch == "arm64" ? "x86_64" : "arm64"
            XCTAssertThrowsError(
                try payload.validatePlatform(platform: "linux", arch: wrongArch, linuxBuildOS: baseline))
            let resources = try inventory(payload).map { row in
                BundleManifest.File(
                    path: row.path.replacingOccurrences(
                        of:
                            "TractandaDocuments_TractandaDocumentConverter.bundle/",
                        with:
                            "TractandaDocuments_TractandaDocumentConverter.resources/"),
                    sha256: row.sha256, size: row.size, mode: row.mode)
            }
            XCTAssertNoThrow(try payload.validate(files: resources))
            for missing in [
                "document-native-closure.json", "libtractanda_docling_pdf.so.1",
                "libtractanda_docling_images.so.1", "ModelAssets.json",
            ] {
                XCTAssertThrowsError(
                    try payload.validate(files: resources.filter { !$0.path.hasSuffix("/" + missing) }))
            }
            let wrongClosure = resources.map { row in
                BundleManifest.File(
                    path: row.path,
                    sha256: row.path == "lib/tractanda/document-native-closure.json"
                        ? String(repeating: "0", count: 64) : row.sha256,
                    size: row.size, mode: row.mode)
            }
            XCTAssertThrowsError(try payload.validate(files: wrongClosure))
            identity["converter"] = prefix + String(repeating: "0", count: 64)
            object["identity"] = identity
            let unknown = try JSONDecoder().decode(
                DocumentExtractionPayload.self,
                from: JSONSerialization.data(withJSONObject: object))
            XCTAssertThrowsError(
                try unknown.validatePlatform(platform: "linux", arch: arch, linuxBuildOS: baseline))
            XCTAssertThrowsError(try unknown.validate(files: resources))
        }
    }

    func testCurrentDocumentProfileStillRequiresExactSourceAdmission() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(DocumentExtractionPayload.pinned)) as? [String: Any])
        let macIdentity = DocumentConverterIdentity(
            runtimeRevision: DocumentConverterIdentity.currentRuntimeCodeSHA256,
            converter: DocumentConverterIdentity.sharedSourceConverter)
        object["identity"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(macIdentity))
        object["runtimeRepository"] = "local-shared"
        for field in [
            "runtimePatchManifestPath", "runtimePatchManifestSHA256", "runtimePatchIdentifier",
            "runtimePatchPath", "runtimePatchSHA256",
        ] { object.removeValue(forKey: field) }
        let qualification = "c47b3af786477862c44fe39aa761e7fe9dd0c7295cb66cb62ece72ce4e71aa4b"
        func source(qualification: String) -> RuntimeSourcePayload {
            RuntimeSourcePayload(
                schema: "tractanda.runtime-source-payload.v1",
                vmlxRevision: "698e6ce2511d227eae9a53b7ed6a032fbf1e65b2",
                mlxRevision: "6b113d2fc115fabb3ea033191c79398b934395c2",
                runtimeCodeSHA256: macIdentity.runtimeRevision,
                executionSHA256: "fdf7855b2feb424ef4ebafe9ff298fd680af936bdb0d90a92d9ffd5a50154ee2",
                sourceReceiptSHA256: String(repeating: "1", count: 64),
                sourceManifestPath: "licenses/RuntimeSources/documents.json",
                sourceManifestSHA256: String(repeating: "2", count: 64),
                qualificationSHA256: qualification)
        }
        var payload = try JSONDecoder().decode(
            DocumentExtractionPayload.self,
            from: JSONSerialization.data(withJSONObject: object))
        XCTAssertThrowsError(try payload.validatePlatform(platform: "macos", arch: "arm64"))
        payload.runtimeSource = source(qualification: qualification)
        XCTAssertNoThrow(try payload.validatePlatform(platform: "macos", arch: "arm64"))
        var linuxObject = object
        let linuxIdentity = DocumentConverterIdentity(
            runtimeRevision: macIdentity.runtimeRevision,
            converter: DocumentConverterIdentity.linuxFP32Converter)
        linuxObject["identity"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(linuxIdentity))
        var linuxWithMacReceipt = try JSONDecoder().decode(
            DocumentExtractionPayload.self, from: JSONSerialization.data(withJSONObject: linuxObject))
        linuxWithMacReceipt.runtimeSource = source(qualification: qualification)
        XCTAssertThrowsError(try linuxWithMacReceipt.validatePlatform(platform: "macos", arch: "arm64"))
        XCTAssertThrowsError(try payload.validatePlatform(platform: "linux", arch: "arm64"))
        XCTAssertThrowsError(try payload.validatePlatform(platform: "macos", arch: "x86_64"))
        payload.runtimeSource = source(qualification: String(repeating: "a", count: 64))
        XCTAssertThrowsError(try payload.validatePlatform(platform: "macos", arch: "arm64"))
        object["identity"] = publishedIdentity(converter: "tractanda.docling-native.v2-idefics3-gelu-f32")
        var hybrid = try JSONDecoder().decode(
            DocumentExtractionPayload.self,
            from: JSONSerialization.data(withJSONObject: object))
        hybrid.runtimeSource = source(qualification: qualification)
        XCTAssertThrowsError(try hybrid.validatePlatform(platform: "macos", arch: "arm64"))
    }

    private func fixture(_ body: (SetupEngine, InstallationReceipt, URL) throws -> Void) throws {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(
            "tdpkg-" + UUID().uuidString)
        // Tiny fixture: one converter marker and receipt metadata, no weights or native process.
        #if canImport(Darwin)
            var filesystem = statfs()
            guard statfs(root.deletingLastPathComponent().path, &filesystem) == 0,
                UInt64(filesystem.f_bavail) * UInt64(filesystem.f_bsize) >= 10 * 1024 * 1024 * 1024 + 1024
                    * 1024
            else { throw XCTSkip("Genuine available-space reserve unavailable for tiny fixture.") }
        #else
            throw XCTSkip("macOS document packaging fixture.")
        #endif
        defer { try? FileManager.default.removeItem(at: root) }
        let roots = SetupRoots(
            platform: .macos, software: root.appendingPathComponent("software"),
            configuration: root.appendingPathComponent("configuration"),
            launchDefinitions: root.appendingPathComponent("jobs"),
            runtime: root.appendingPathComponent("run"), data: root.appendingPathComponent("store"),
            indexes: root.appendingPathComponent("index"), commands: root.appendingPathComponent("commands"))
        let release = roots.software.appendingPathComponent("releases/test")
        let converter = release.appendingPathComponent(DocumentExtractionPayload.pinned.converterPath)
        try FileManager.default.createDirectory(
            at: converter.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("tiny fixture converter".utf8).write(to: converter)
        // Service-definition tests inspect the same release manifest as real installation.
        // Inventory validation has separate tests; this fixture never starts the marker executable.
        try JSONEncoder().encode(
            BundleManifest(
                version: "0.1.0-package-test", platform: "macos", arch: "arm64",
                files: try inventory(), documentExtraction: .pinned, canonicalFormats: .current)
        ).write(to: release.appendingPathComponent("bundle-manifest.json"))
        var receipt = try InstallationReceipt(
            options: SetupOptions(name: "preview", bundle: release), roots: roots,
            owner: "owner", release: release, manifestSHA256: String(repeating: "1", count: 64))
        receipt.documentExtraction = .pinned
        receipt.documentScratchDirectory =
            roots.configuration.appendingPathComponent("document-state/preview/scratch").path
        receipt.documentPreparationDirectory =
            roots.configuration.appendingPathComponent("document-state/preview/prepared").path
        let engine = SetupEngine(roots: roots, rootCheck: { true }, trustedOwnership: false)
        try body(engine, receipt, converter)
    }

    func testReceiptServiceFlagsAndPrivatePathsAreBoundToInstance() throws {
        try fixture { engine, receipt, _ in
            let dictionary = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: engine.serviceDefinition(receipt), format: nil)
                    as? [String: Any])
            let arguments = try XCTUnwrap(dictionary["ProgramArguments"] as? [String])
            let descriptor = DocumentExtractionPayload.pinned
            for (flag, path) in [
                (
                    "--document-converter",
                    URL(fileURLWithPath: receipt.release).appendingPathComponent(descriptor.converterPath)
                        .path
                ),
                (
                    "--document-model-directory",
                    URL(fileURLWithPath: receipt.release).appendingPathComponent(descriptor.modelDirectory)
                        .path
                ),
                ("--document-scratch-directory", receipt.documentScratchDirectory!),
            ] {
                let index = try XCTUnwrap(arguments.firstIndex(of: flag))
                XCTAssertEqual(arguments[index + 1], path)
            }
            var invalid = receipt
            invalid.documentScratchDirectory = receipt.store
            XCTAssertThrowsError(try engine.serviceDefinition(invalid))
            XCTAssertFalse(arguments.contains("--document-preparation-directory"))
            var retained = receipt
            retained.documentPreparationDirectory = receipt.release
            XCTAssertNoThrow(try engine.serviceDefinition(retained))
        }
    }

    func testConfiguredReadinessUsesOnlyActualDaemonFields() throws {
        try fixture { engine, receipt, converter in
            let identity = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(try XCTUnwrap(receipt.documentExtraction).identity))
            let hash = SHA256.hash(data: try Data(contentsOf: converter)).map { String(format: "%02x", $0) }
                .joined()
            let extraction: [String: Any] = [
                "state": "configured", "identity": identity,
                "executableSHA256": hash, "requiresPreparedInput": false,
            ]
            let info: [String: Any] = [
                "documentExtraction": extraction,
                "documentJobs": [
                    "protocol": DocumentExtractionPayload.pinned.workerProtocol,
                    "workerPoolProtocol": DocumentExtractionPayload.pinned.workerPoolProtocol!,
                ],
            ]
            XCTAssertNoThrow(try engine.verifyDocumentReadiness(receipt, info: info))
            let oldInfo: [String: Any] = [
                "documentExtraction": extraction,
                "documentJobs": ["protocol": DocumentExtractionPayload.pinned.workerProtocol],
            ]
            XCTAssertThrowsError(try engine.verifyDocumentReadiness(receipt, info: oldInfo))
            var historical = receipt
            historical.documentExtraction = .legacyPinned
            XCTAssertNoThrow(try engine.verifyDocumentReadiness(historical, info: oldInfo))
            for (key, value) in [
                ("state", "unavailable" as Any), ("executableSHA256", "wrong" as Any),
                ("requiresPreparedInput", true as Any),
            ] {
                var bad = extraction
                bad[key] = value
                XCTAssertThrowsError(
                    try engine.verifyDocumentReadiness(
                        receipt, info: ["documentExtraction": bad, "documentJobs": info["documentJobs"]!]))
            }
            XCTAssertThrowsError(
                try engine.verifyDocumentReadiness(receipt, info: ["documentExtraction": extraction]))
        }
    }

    func testOptionalDocumentReceiptDecodesOlderReceiptWithoutInventedConfiguration() throws {
        try fixture { _, receipt, _ in
            var json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt)) as? [String: Any])
            for field in ["documentExtraction", "documentScratchDirectory", "documentPreparationDirectory"] {
                json.removeValue(forKey: field)
            }
            let decoded = try JSONDecoder().decode(
                InstallationReceipt.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertNil(decoded.documentExtraction)
            XCTAssertNil(decoded.documentScratchDirectory)
            XCTAssertNil(decoded.documentPreparationDirectory)
        }
    }
    final class LifecycleRunner: SetupProcessRunning, @unchecked Sendable {
        var jobs = Set<String>()
        var failNextBootstrap = false
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) throws
            -> ProcessResult
        {
            if let bootstrap = arguments.firstIndex(of: "--bootstrap-store") {
                do {
                    let identity = try StoreBootstrap.initialize(
                        store: URL(fileURLWithPath: arguments[bootstrap + 1]),
                        indexDirectory: URL(fileURLWithPath: arguments[bootstrap + 2]),
                        owner: arguments[bootstrap + 3], instance: arguments[bootstrap + 4],
                        commonStoreID: arguments.count > bootstrap + 5 ? arguments[bootstrap + 5] : nil)
                    return ProcessResult(status: 0, output: identity.map { $0.replicaID + "\n" } ?? "")
                }
            }
            guard executable == "/bin/launchctl" else { return ProcessResult(status: 0) }
            switch arguments.first {
            case "print": return ProcessResult(status: jobs.contains(arguments[1]) ? 0 : 1)
            case "bootstrap":
                if failNextBootstrap {
                    failNextBootstrap = false
                    return ProcessResult(status: 1, output: "fixture startup failure")
                }
                jobs.insert(
                    "system/" + URL(fileURLWithPath: arguments[2]).deletingPathExtension().lastPathComponent)
            case "bootout": jobs.remove(arguments[1])
            default: break
            }
            return ProcessResult(status: 0)
        }
    }

    private func lifecycle(_ body: (SetupEngine, SetupOptions, LifecycleRunner) throws -> Void) throws {
        try fixture { originalEngine, _, _ in
            let roots = originalEngine.roots
            let bundle = roots.software.deletingLastPathComponent().appendingPathComponent("bundle")
            var files: [BundleManifest.File] = []
            for name in [
                "bin/tractanda", "bin/tractanda-tui", "bin/tractanda-mcp", "bin/tractanda-setup",
                "lib/runtime", "templates/starter-categories.json", "docs/index.html", "licenses/LICENSE",
                "bin/Tractanda_TractandaWeb.bundle/Contents/Resources/Kanban.html",
            ] {
                let path = bundle.appendingPathComponent(name)
                try FileManager.default.createDirectory(
                    at: path.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o755])
                let data = Data(("tiny fixture " + name).utf8)
                try data.write(to: path)
                let mode: UInt16 = name.hasPrefix("bin/tractanda") ? 0o755 : 0o644
                try FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: mode)], ofItemAtPath: path.path)
                files.append(
                    .init(
                        path: name,
                        sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                        size: UInt64(data.count), mode: mode))
            }
            #if arch(arm64)
                let arch = "arm64"
            #else
                let arch = "x86_64"
            #endif
            try JSONEncoder().encode(
                BundleManifest(
                    version: "0.1.0-package-test", platform: "macos", arch: arch, files: files,
                    canonicalFormats: .current)
            )
            .write(to: bundle.appendingPathComponent("bundle-manifest.json"))
            let owner = try SystemAccountDirectory().user(forUID: getuid()).name
            let options = SetupOptions(name: "preview", owner: owner, bundle: bundle)
            let runner = LifecycleRunner()
            let installer = SetupEngine(
                roots: roots, runner: runner, rootCheck: { true }, trustedOwnership: false,
                peerStatusCall: { _, _ in
                    try .init(state: .disabled, synchronization: .init(state: .disabled))
                },
                readinessCheck: { _, _, _ in })
            try installer.install(options)
            try body(installer, options, runner)
        }
    }

    func testWorkspacePreparationCreatesPrivateDistinctDirectoriesAndRetainsMarkers() throws {
        try fixture { engine, supplied, _ in
            var first = supplied
            first.documentScratchDirectory = nil
            first.documentPreparationDirectory = nil
            try engine.prepareDocumentState(&first, uid: getuid())
            let scratch = try engine.documentStatePaths(first)
            XCTAssertNil(first.documentPreparationDirectory)
            let legacyPreparation = engine.roots.configuration.appendingPathComponent(
                "document-state/preview/prepared")
            XCTAssertFalse(FileManager.default.fileExists(atPath: legacyPreparation.path))
            try FileManager.default.createDirectory(
                at: legacyPreparation, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            first.documentPreparationDirectory = legacyPreparation.path
            for path in [scratch] {
                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeDirectory)
                XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
                for reserved in [first.store, first.indexDirectory, first.release] {
                    XCTAssertFalse(path.hasPrefix(reserved + "/"))
                    XCTAssertFalse(reserved.hasPrefix(path + "/"))
                }
            }
            let marker = legacyPreparation.appendingPathComponent("retained-job")
            try Data("prepared job".utf8).write(to: marker)
            try engine.prepareDocumentState(&first, uid: getuid())
            XCTAssertEqual(try Data(contentsOf: marker), Data("prepared job".utf8))
            var second = try InstallationReceipt(
                options: SetupOptions(name: "second", bundle: URL(fileURLWithPath: first.release)),
                roots: engine.roots, owner: first.owner, release: URL(fileURLWithPath: first.release),
                manifestSHA256: first.manifestSHA256)
            second.documentExtraction = .pinned
            try engine.prepareDocumentState(&second, uid: getuid())
            XCTAssertNotEqual(first.documentScratchDirectory, second.documentScratchDirectory)
            XCTAssertNil(second.documentPreparationDirectory)
            XCTAssertEqual(first.documentPreparationDirectory, legacyPreparation.path)
            let unsafe = URL(fileURLWithPath: second.documentScratchDirectory!)
            try FileManager.default.removeItem(at: unsafe)
            try Data("unexpected file".utf8).write(to: unsafe)
            XCTAssertThrowsError(try engine.prepareDocumentState(&second, uid: getuid()))
        }
    }

    func testReadinessFailurePreservesUnderlyingProtocolError() throws {
        try lifecycle { engine, options, runner in
            let failing = SetupEngine(
                roots: engine.roots, runner: runner, rootCheck: { true }, trustedOwnership: false,
                peerStatusCall: { _, _ in
                    try .init(state: .disabled, synchronization: .init(state: .disabled))
                },
                readinessCheck: { _, _, _ in throw TractandaError("fixtureReadiness", "Exact readiness cause")
                })
            XCTAssertThrowsError(try failing.install(options, upgrade: true)) { error in
                XCTAssertTrue(String(describing: error).contains("fixtureReadiness: Exact readiness cause"))
            }
        }
    }

    func testFailedCandidateRegistrationRestoresDocumentReceiptOrPriorAbsence() throws {
        for hadDocuments in [false, true] {
            try lifecycle { installer, options, runner in
                var previous = try XCTUnwrap(installer.readReceipt(options.name))
                if hadDocuments {
                    previous.documentExtraction = .pinned
                    try installer.prepareDocumentState(&previous, uid: getuid())
                    try installer.replaceRegistration(&previous)
                }
                let definition = installer.definitionURL(options.name)
                let previousDefinition = try Data(contentsOf: definition)
                let canonical = URL(fileURLWithPath: previous.store).appendingPathComponent(
                    "canonical-marker")
                try Data("canonical retained".utf8).write(to: canonical)
                var candidate = previous
                candidate.release = installer.roots.software.appendingPathComponent("releases/candidate").path
                try FileManager.default.copyItem(
                    at: URL(fileURLWithPath: previous.release), to: URL(fileURLWithPath: candidate.release))
                candidate.manifestSHA256 = try installer.sha256(
                    URL(fileURLWithPath: candidate.release).appendingPathComponent("bundle-manifest.json"))
                candidate.releases[candidate.release] = candidate.manifestSHA256
                candidate.documentExtraction = .pinned
                try installer.prepareDocumentState(&candidate, uid: getuid())
                let legacyPreparation = installer.roots.configuration.appendingPathComponent(
                    "document-state/preview/prepared")
                try FileManager.default.createDirectory(
                    at: legacyPreparation, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                let prepared = legacyPreparation.appendingPathComponent("prepared-job")
                let job = URL(fileURLWithPath: candidate.documentScratchDirectory!).appendingPathComponent(
                    "job-state")
                try Data("prepared retained".utf8).write(to: prepared)
                try Data("operational retained".utf8).write(to: job)
                runner.failNextBootstrap = true
                XCTAssertThrowsError(try installer.replaceRegistration(&candidate))
                XCTAssertNotEqual(try Data(contentsOf: definition), previousDefinition)
                try installer.restoreRegistrationSnapshot(
                    &candidate, previous: previous,
                    release: URL(fileURLWithPath: candidate.release), digest: candidate.manifestSHA256,
                    oldDefinition: previousDefinition, oldEmbeddingDefinition: nil)
                let restored = try XCTUnwrap(installer.readReceipt(options.name))
                XCTAssertEqual(restored.documentExtraction, previous.documentExtraction)
                XCTAssertEqual(restored.documentScratchDirectory, previous.documentScratchDirectory)
                XCTAssertEqual(restored.documentPreparationDirectory, previous.documentPreparationDirectory)
                XCTAssertEqual(restored.definitionSHA256, previous.definitionSHA256)
                XCTAssertEqual(restored.release, previous.release)
                XCTAssertEqual(restored.releases[candidate.release], candidate.manifestSHA256)
                XCTAssertEqual(try Data(contentsOf: definition), previousDefinition)
                XCTAssertEqual(try Data(contentsOf: canonical), Data("canonical retained".utf8))
                XCTAssertEqual(try Data(contentsOf: prepared), Data("prepared retained".utf8))
                XCTAssertEqual(try Data(contentsOf: job), Data("operational retained".utf8))
                XCTAssertTrue(runner.jobs.contains(installer.label(options.name)))
            }
        }
    }

    func testUninstallPreservesDocumentJobWorkspacesAndNormalSharedReleaseProtection() throws {
        try lifecycle { installer, options, _ in
            let other = SetupOptions(name: "second", owner: options.owner, bundle: options.bundle)
            try installer.install(other)
            var receipt = try XCTUnwrap(installer.readReceipt(options.name))
            receipt.documentExtraction = .pinned
            try installer.prepareDocumentState(&receipt, uid: getuid())
            try installer.replaceRegistration(&receipt)
            let canonical = URL(fileURLWithPath: receipt.store).appendingPathComponent("canonical-marker")
            let legacyPreparation = installer.roots.configuration.appendingPathComponent(
                "document-state/preview/prepared")
            try FileManager.default.createDirectory(
                at: legacyPreparation, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let prepared = legacyPreparation.appendingPathComponent("prepared-job")
            let job = URL(fileURLWithPath: receipt.documentScratchDirectory!).appendingPathComponent(
                "job-state")
            let index = URL(fileURLWithPath: receipt.indexDirectory).appendingPathComponent(
                "durable-job-metadata")
            for marker in [canonical, prepared, job, index] {
                try Data(marker.lastPathComponent.utf8).write(to: marker)
            }
            try installer.uninstall(options)
            XCTAssertFalse(installer.exists(installer.definitionURL(options.name)))
            let removed = try XCTUnwrap(installer.readReceipt(options.name))
            XCTAssertEqual(removed.state, .removed)
            XCTAssertEqual(removed.documentExtraction, receipt.documentExtraction)
            XCTAssertEqual(removed.documentScratchDirectory, receipt.documentScratchDirectory)
            XCTAssertTrue(installer.exists(URL(fileURLWithPath: receipt.release)))
            for marker in [canonical, prepared, job, index] {
                XCTAssertEqual(try Data(contentsOf: marker), Data(marker.lastPathComponent.utf8))
            }
            try installer.uninstall(other)
            XCTAssertFalse(installer.exists(URL(fileURLWithPath: receipt.release)))
            for marker in [canonical, prepared, job, index] { XCTAssertTrue(installer.exists(marker)) }
        }
    }
}
