#if os(Linux)
    import Crypto
    import Foundation
    import Glibc
    import TractandaClient
    import XCTest
    @testable import TractandaCore

    final class DocumentLinuxRuntimeClosureTests: XCTestCase {
        private func digest(_ bytes: Data) -> String {
            SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
        private func fixture() throws -> (URL, String, String) {
            // Estimated fixture <16KiB; existing guarded helpers enforce reserve/cap.
            try AttachmentFixtureCapacity.requireFree()
            let root = try GuardedFixtureDirectory.create(
                prefix: "closure-", source: #fileID, test: #function)
            for relative in ["", "lib", "lib/tractanda", "licenses", "licenses/RuntimeSources"] {
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent(relative),
                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            let bytes = Data("tiny private commitment fixture".utf8)
            let payload = root.appendingPathComponent("lib/private-fixture")
            try bytes.write(to: payload)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: payload.path)
            #if arch(arm64)
                let arch = "arm64"
                let machine = 183
            #else
                let arch = "amd64"
                let machine = 62
            #endif
            let manifestBytes = Data("fixture source manifest".utf8)
            let manifestPath = "licenses/RuntimeSources/fixture.json"
            let manifest = root.appendingPathComponent(manifestPath)
            try manifestBytes.write(to: manifest)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: manifest.path)
            let identity = DocumentConverterIdentity()
            let descriptor: [String: Any] = [
                "schema": "tractanda.document-native-closure.v2", "operatingSystem": "linux",
                "architecture": arch, "backend": "tractanda.linux-raster.v1-pdfium-agg-srgb",
                "runtimeBaseRevision": "fixture-vmlx-revision",
                "runtimeSource": [
                    "schema": "tractanda.runtime-source-payload.v1",
                    "vmlxRevision": "fixture-vmlx-revision", "mlxRevision": "fixture-mlx-revision",
                    "runtimeCodeSHA256": identity.runtimeRevision,
                    "executionSHA256": String(repeating: "b", count: 64),
                    "sourceReceiptSHA256": String(repeating: "c", count: 64),
                    "sourceManifestPath": manifestPath, "sourceManifestSHA256": digest(manifestBytes),
                    "qualificationSHA256": String(repeating: "d", count: 64),
                ],
                "modelAssetsSHA256": "64894c93726b0b76d2eb5c20f001c61d6fc2eea1ef848b23773ba60cae9e00ef",
                "preprocessing": "opaque-rgb-content-crop-hf4561-pillow123-grid-v2",
                "parser": "doctags-strict-v1",
                "sourceRevisions": ["fixture": "not-runtime-admission"], "patchSHA256s": [String: String](),
                "buildProvenanceSHA256": String(repeating: "a", count: 64),
                "files": [
                    [
                        "path": "lib/private-fixture", "sha256": digest(bytes), "size": bytes.count,
                        "mode": 0o444,
                    ],
                    [
                        "path": manifestPath, "sha256": digest(manifestBytes), "size": manifestBytes.count,
                        "mode": 0o444,
                    ],
                ],
                "privateDependencies": [
                    [
                        "path": "bin/tractanda-document-converter", "soname": NSNull(),
                        "needed": ["libc.so.6"], "runpath": [String](), "machine": machine,
                    ]
                ],
                "osDependencies": [
                    [
                        "soname": "libc.so.6", "provider": "libc6", "version": "2.41",
                        "requiredSymbolVersions": ["GLIBC_2.2.5"],
                    ]
                ],
            ]
            let data = try JSONSerialization.data(withJSONObject: descriptor, options: [.sortedKeys])
            try data.write(to: root.appendingPathComponent(DocumentLinuxRuntimeClosure.relativePath))
            return (root, digest(data), arch)
        }
        private func verify(_ value: (URL, String, String)) throws -> String {
            try DocumentLinuxRuntimeClosure.verify(
                prefix: value.0.path, expected: value.1,
                architecture: value.2, owner: getuid())
        }
        func testExactPrivateCommitmentAndOSPolicyProvenance() throws {
            let value = try fixture()
            defer { try? FileManager.default.removeItem(at: value.0) }
            XCTAssertEqual(try verify(value), value.1)
            // This focused guard fixture neither executes nor admits its fake ELF declaration.
            // OS entries are ABI/provider metadata, not SDK file hash/path pins.
        }
        func testSharedRuntimeCommitsThreeModelManifestsAndTheFinalExecutable() throws {
            let value = try fixture()
            defer { try? FileManager.default.removeItem(at: value.0) }
            let descriptorPath = value.0.appendingPathComponent(DocumentLinuxRuntimeClosure.relativePath)
            var descriptor = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: descriptorPath)) as? [String: Any])
            var source = try XCTUnwrap(descriptor["runtimeSource"] as? [String: Any])
            var files = try XCTUnwrap(descriptor["files"] as? [[String: Any]])
            let identity = DocumentModelProfile.granite500mV2.identity
            source["runtimeCodeSHA256"] = identity.runtimeRevision
            descriptor.removeValue(forKey: "modelAssetsSHA256")
            descriptor["runtimeSource"] = source
            descriptor["schema"] = LinuxDocLangClosureCommitments.schema
            descriptor["preprocessing"] = identity.preprocessing
            descriptor["parser"] = identity.parser

            func writeFixture(_ text: String, _ path: String, mode: Int = 0o444) throws -> [String: Any] {
                let url = value.0.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                let bytes = Data(text.utf8)
                try bytes.write(to: url)
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
                return ["path": path, "sha256": digest(bytes), "size": bytes.count, "mode": mode]
            }
            let executable = try writeFixture(
                "converter fixture", "bin/tractanda-document-converter", mode: 0o555)
            let buildProvenance = try writeFixture(
                "build fixture", "licenses/Docling/linux-build-provenance.json")
            descriptor["buildProvenanceSHA256"] = buildProvenance["sha256"]
            files.append(buildProvenance)
            var profiles: [String: Any] = [:]
            let models: [(DocumentModelProfile, String)] = [
                (.granite258M, "ModelAssets.json"),
                (.granite500mV2, "DocLang500MAssets.json"), (.granite2bV2, "DocLang2BAssets.json"),
            ]
            for (model, filename) in models {
                let path = "bin/TractandaDocuments_TractandaDocumentConverter.resources/" + filename
                let contents: String
                if model == .granite258M {
                    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                        .deletingLastPathComponent().deletingLastPathComponent()
                        .appendingPathComponent(
                            "Packages/TractandaDocuments/Sources/TractandaDocumentConverter/Resources/ModelAssets.json"
                        )
                    contents = try String(contentsOf: source, encoding: .utf8)
                } else {
                    contents = model.rawValue
                }
                let manifest = try writeFixture(contents, path)
                files.append(manifest)
                profiles[model.rawValue] = [
                    "assetsPath": path,
                    "assetsSHA256": try XCTUnwrap(manifest["sha256"]),
                    "identity": try JSONSerialization.jsonObject(
                        with: JSONEncoder().encode(model.identityOnDocLangRuntime)),
                ]
            }
            descriptor["files"] = files
            descriptor["modelProfiles"] = profiles
            let executableHash = try XCTUnwrap(executable["sha256"] as? String)
            func verifyDocLang(
                _ profile: DocumentModelProfile, executableSHA256: String
            ) throws -> (verified: String, commitment: String) {
                let bytes = try JSONSerialization.data(withJSONObject: descriptor, options: [.sortedKeys])
                try bytes.write(to: descriptorPath)
                let commitment = digest(bytes)
                let verified = try DocumentLinuxRuntimeClosure.verify(
                    prefix: value.0.path, expected: commitment, architecture: value.2, owner: getuid(),
                    profile: profile, executableSHA256: executableSHA256)
                return (verified, commitment)
            }
            for (model, _) in models {
                let result = try verifyDocLang(model, executableSHA256: executableHash)
                XCTAssertEqual(result.verified, result.commitment, model.rawValue)
            }
            XCTAssertThrowsError(
                try verifyDocLang(.granite500mV2, executableSHA256: String(repeating: "f", count: 64))
            ) {
                XCTAssertEqual(
                    $0 as? TractandaError,
                    TractandaError("documentConverter", "Linux DocLang executable hash differs"))
            }
            let allProfiles = profiles
            profiles.removeValue(forKey: DocumentModelProfile.granite2bV2.rawValue)
            descriptor["modelProfiles"] = profiles
            XCTAssertThrowsError(try verifyDocLang(.granite500mV2, executableSHA256: executableHash)) {
                XCTAssertEqual(
                    $0 as? TractandaError,
                    TractandaError("documentConverter", "Linux DocLang profile set differs"))
            }
            descriptor["modelProfiles"] = allProfiles
            source["runtimeCodeSHA256"] = DocumentConverterIdentity.currentRuntimeCodeSHA256
            descriptor["runtimeSource"] = source
            XCTAssertThrowsError(try verifyDocLang(.granite500mV2, executableSHA256: executableHash)) {
                XCTAssertEqual(
                    $0 as? TractandaError,
                    TractandaError(
                        "documentConverter",
                        "Selected native source provenance differs from the compiled current profile"))
            }
        }
        func testHistoricalAndMismatchedSourceCannotReplaceSelectedSource() throws {
            let value = try fixture()
            defer { try? FileManager.default.removeItem(at: value.0) }
            let path = value.0.appendingPathComponent(DocumentLinuxRuntimeClosure.relativePath)
            let original = try Data(contentsOf: path)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            var source = try XCTUnwrap(object["runtimeSource"] as? [String: Any])
            source["runtimeCodeSHA256"] = String(repeating: "e", count: 64)
            object["runtimeSource"] = source
            var altered = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try altered.write(to: path)
            XCTAssertThrowsError(
                try DocumentLinuxRuntimeClosure.verify(
                    prefix: value.0.path, expected: digest(altered), architecture: value.2, owner: getuid())
            ) {
                XCTAssertTrue(String(describing: $0).contains("Selected native source provenance differs"))
            }
            object.removeValue(forKey: "runtimeSource")
            object["schema"] = "tractanda.document-native-closure.v1"
            object["runtimeBaseRevision"] = "61a4b20d4ad01b10466e8fc94c50402a9f994430"
            altered = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try altered.write(to: path)
            XCTAssertThrowsError(
                try DocumentLinuxRuntimeClosure.verify(
                    prefix: value.0.path, expected: digest(altered), architecture: value.2, owner: getuid())
            ) {
                XCTAssertTrue(String(describing: $0).contains("Historical native closure cannot stand in"))
            }
        }
        func testChangedDescriptorAndChangedPrivateFileFailClosed() throws {
            let value = try fixture()
            defer { try? FileManager.default.removeItem(at: value.0) }
            let descriptor = value.0.appendingPathComponent(DocumentLinuxRuntimeClosure.relativePath)
            let original = try Data(contentsOf: descriptor)
            try (original + Data([10])).write(to: descriptor)
            XCTAssertThrowsError(try verify(value))
            try original.write(to: descriptor)
            let payload = value.0.appendingPathComponent("lib/private-fixture")
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: payload.path)
            try Data("different".utf8).write(to: payload)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: payload.path)
            XCTAssertThrowsError(try verify(value))
        }
        func testSymbolicPrivateFileAndWritableFileFailClosed() throws {
            let value = try fixture()
            defer { try? FileManager.default.removeItem(at: value.0) }
            let payload = value.0.appendingPathComponent("lib/private-fixture")
            try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: payload.path)
            XCTAssertThrowsError(try verify(value))
            try FileManager.default.removeItem(at: payload)
            try FileManager.default.createSymbolicLink(
                atPath: payload.path, withDestinationPath: "/etc/passwd")
            XCTAssertThrowsError(try verify(value))
        }
        func testRuntimeClaimsCannotSelectCompiledAdmissionBranch() throws {
            let value = try fixture()
            defer { try? FileManager.default.removeItem(at: value.0) }
            let compiled = try DocumentLinuxRuntimeClosure.compiledCurrentDigest()
            let path = value.0.appendingPathComponent(DocumentLinuxRuntimeClosure.relativePath)
            var object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
            object["claimedCurrentIdentity"] = "unadmitted-helper"
            try JSONSerialization.data(withJSONObject: object).write(to: path)
            XCTAssertEqual(try DocumentLinuxRuntimeClosure.compiledCurrentDigest(), compiled)
            let configuration = DocumentConverterConfiguration(
                executablePath: value.0.appendingPathComponent("bin/tractanda-document-converter").path,
                modelDirectory: value.0.path, scratchDirectory: value.0.path)
            XCTAssertThrowsError(try DocumentLinuxRuntimeClosure.preflight(configuration))
            XCTAssertThrowsError(try verify(value))
            let altered = try Data(contentsOf: path)
            XCTAssertThrowsError(
                try DocumentLinuxRuntimeClosure.verify(
                    prefix: value.0.path, expected: digest(altered), architecture: value.2, owner: getuid()),
                "Unknown claimed-identity fields remain invalid even with a self-computed manifest hash")
        }
    }
#endif
