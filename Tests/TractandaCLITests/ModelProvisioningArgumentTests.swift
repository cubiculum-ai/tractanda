import Foundation
import TractandaClient
import TractandaCore
import TractandaServer
import XCTest

@testable import TractandaCLI

final class ModelProvisioningArgumentTests: XCTestCase {
    func testProvisioningFlagsRequirePairedAbsoluteManifestAndStorage() throws {
        let base = ["daemon", "/tmp/model-store", "/tmp/model.sock"]
        XCTAssertThrowsError(
            try daemonConfiguration(from: base + ["--model-storage-directory", "/tmp/models"]))
        XCTAssertThrowsError(
            try daemonConfiguration(from: base + ["--model-provisioning-manifest", "/tmp/missing.json"]))
        XCTAssertThrowsError(
            try daemonConfiguration(from: base + ["--model-adoption-directory", "/tmp/models"]))
    }
    func testModelManifestPinsDoclingWithoutRequiringDirectoryAtArgumentParse() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            "model-args-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let artifact = ModelArtifactManifest(
            identifier: "granite-docling-258m-mlx", repository: "fixture/docling",
            revision: String(repeating: "b", count: 40),
            files: [.init(path: "config.json", size: 2, sha256: String(repeating: "a", count: 64))])
        let manifest = root.appendingPathComponent("manifest.json")
        try JSONEncoder().encode(ModelProvisioningCatalog(artifacts: [artifact])).write(to: manifest)
        let models = root.appendingPathComponent("models")
        let config = try daemonConfiguration(from: [
            "daemon", "/tmp/model-store", "/tmp/model.sock",
            "--model-provisioning-manifest", manifest.path, "--model-storage-directory", models.path,
            "--document-converter", "/usr/bin/true", "--document-model-directory",
            artifact.directory(in: models).path,
            "--document-scratch-directory", root.appendingPathComponent("scratch").path,
        ])
        XCTAssertEqual(config.documentConverter?.modelArtifact, artifact)
        XCTAssertFalse(config.documentConverter!.modelIsReady)
        XCTAssertEqual(config.modelProvisioning?.storageDirectory, models.path)
    }
    func testDocumentModelSelectionIsExplicitAndSurvivesConfigurationRoundTrip() throws {
        let base = ["daemon", "/tmp/profile-store", "/tmp/profile.sock"]
        let worker = [
            "--document-converter", "/usr/bin/true", "--document-model-directory", "/tmp/v2-weights",
            "--document-scratch-directory", "/tmp/scratch",
        ]
        for profile in DocumentModelProfile.allCases {
            let config = try daemonConfiguration(
                from: base + worker + ["--document-profile", profile.rawValue])
            let decoded = try JSONDecoder().decode(
                DaemonConfiguration.self, from: JSONEncoder().encode(config))
            XCTAssertEqual(decoded.documentConverter?.selectedProfile, profile)
        }
        let old = try daemonConfiguration(from: base + worker)
        XCTAssertEqual(old.documentConverter?.selectedProfile, .granite258M)
        XCTAssertFalse(
            String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("modelProfile"))
        XCTAssertThrowsError(try daemonConfiguration(from: base + ["--document-profile", "v2-500m"]))
        XCTAssertThrowsError(
            try daemonConfiguration(from: base + worker + ["--document-profile", "unknown"]))
        XCTAssertThrowsError(
            try daemonConfiguration(
                from: base + worker + ["--document-profile", "258m", "--document-profile", "v2-2b"]))
    }

    #if os(macOS)
        func testDaemonResolvesExactProducerFromConfiguredExecutable() throws {
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(
                    "producer-identity-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let executable = root.appendingPathComponent("helper")
            let arguments = [
                "daemon", "/tmp/profile-store", "/tmp/profile.sock",
                "--document-converter", executable.path, "--document-model-directory", "/tmp/weights",
                "--document-scratch-directory", root.appendingPathComponent("scratch").path,
            ]
            let profile = DocumentModelProfile.granite258M
            let parsed = try daemonConfiguration(from: arguments)
            XCTAssertEqual(parsed.documentConverter?.producerIdentity, profile.identity)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            func encodeIdentity(_ identity: DocumentConverterIdentity) throws -> String {
                String(decoding: try encoder.encode(identity), as: UTF8.self)
            }
            func writeHelper(report: String, status: Int = 0, mode: Int = 0o700, coldStart: Bool = false)
                throws
            {
                let script = """
                    #!/bin/sh
                    test "$#" -eq 1 && test "$1" = --document-identity-v1 || exit 99
                    \(coldStart ? "sleep 6" : ":")
                    cat <<'IDENTITY'
                    \(report)
                    IDENTITY
                    exit \(status)
                    """
                try script.write(to: executable, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes(
                    [.posixPermissions: mode], ofItemAtPath: executable.path)
            }
            for identity in [profile.identity, profile.identityOnDocLangRuntime] {
                try writeHelper(report: encodeIdentity(identity))
                let resolved = try daemonConfiguration(from: arguments, resolveDocumentProducer: true)
                XCTAssertEqual(resolved.documentConverter?.selectedProfile, profile)
                XCTAssertEqual(resolved.documentConverter?.producerIdentity, identity)
                XCTAssertEqual(try encoder.encode(resolved), try encoder.encode(parsed))
            }
            let valid = try encodeIdentity(profile.identity)
            try writeHelper(report: valid, coldStart: true)
            XCTAssertEqual(
                try daemonConfiguration(from: arguments, resolveDocumentProducer: true)
                    .documentConverter?.producerIdentity, profile.identity)
            try writeHelper(report: encodeIdentity(DocumentModelProfile.granite500mV2.identity))
            XCTAssertThrowsError(try daemonConfiguration(from: arguments, resolveDocumentProducer: true))
            try writeHelper(report: "{}")
            XCTAssertThrowsError(try daemonConfiguration(from: arguments, resolveDocumentProducer: true))
            try writeHelper(report: valid + "\nextra")
            XCTAssertThrowsError(try daemonConfiguration(from: arguments, resolveDocumentProducer: true))
            try writeHelper(report: valid, status: 1)
            XCTAssertThrowsError(try daemonConfiguration(from: arguments, resolveDocumentProducer: true))
            try writeHelper(report: valid, mode: 0o722)
            XCTAssertThrowsError(try daemonConfiguration(from: arguments, resolveDocumentProducer: true))
        }
    #endif
}
