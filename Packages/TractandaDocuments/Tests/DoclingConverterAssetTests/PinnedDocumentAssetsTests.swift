import Foundation
import Testing

@testable import TractandaDocumentConverter

struct PinnedDocumentAssetsTests {
    private struct Fixture {
        let root: URL
        let model: URL
        let manifest: PinnedDocumentAssets

        init(processorOverrides: [String: Any] = [:], imageSequenceLength: Int = 64) throws {
            let bundled = try PinnedDocumentAssets.bundled()
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let model = root.appendingPathComponent(bundled.revision)
            try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
            do {
                let preprocessor: [String: Any] = [
                    "processor_class": "Idefics3Processor",
                    "image_mean": [0.5, 0.5, 0.5],
                    "image_std": [0.5, 0.5, 0.5],
                    "size": ["longest_edge": 2048],
                    "max_image_size": ["longest_edge": 512],
                ]
                let configData = try JSONSerialization.data(
                    withJSONObject: preprocessor.merging(processorOverrides) { _, override in override })
                let processorData = try JSONSerialization.data(withJSONObject: [
                    "processor_class": "Idefics3Processor", "image_seq_len": imageSequenceLength,
                ])
                let files = try bundled.files.map { asset -> [String: Any] in
                    let data =
                        switch asset.file {
                        case "preprocessor_config.json": configData
                        case "processor_config.json": processorData
                        default: Data(asset.file.utf8)
                        }
                    try data.write(to: model.appendingPathComponent(asset.file))
                    return ["file": asset.file, "bytes": data.count, "sha256": sha256(data)]
                }
                let data = try JSONSerialization.data(withJSONObject: [
                    "revision": bundled.revision, "files": files,
                ])
                manifest = try JSONDecoder().decode(PinnedDocumentAssets.self, from: data)
                self.root = root
                self.model = model
            } catch {
                try? FileManager.default.removeItem(at: root)
                throw error
            }
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }

        func verify() throws {
            try manifest.verify(in: model, revision: model.lastPathComponent)
        }
    }

    @Test func acceptsPinnedFilesWithSiblingActivationMarker() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data().write(
            to: fixture.root.appendingPathComponent(fixture.manifest.revision + ".verified.json"))
        var updates: [(Int64, Int64)] = []
        try fixture.manifest.verify(in: fixture.model, revision: fixture.manifest.revision) {
            updates.append(($0, $1))
        }
        let total = fixture.manifest.files.reduce(Int64(0)) { $0 + Int64($1.bytes) }
        #expect(updates.last?.0 == total)
        #expect(updates.allSatisfy { $0.1 == total })
    }

    @Test(arguments: ["adapter_config.json", "model-extra.safetensors", ".foreign"])
    func rejectsExtraFiles(name: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data().write(to: fixture.model.appendingPathComponent(name))
        #expect(throws: (any Error).self) { try fixture.verify() }
    }

    @Test func rejectsMissingAndChangedPinnedFile() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let asset = fixture.model.appendingPathComponent("README.md")
        try Data(repeating: 0, count: "README.md".utf8.count).write(to: asset)
        #expect(throws: (any Error).self) { try fixture.verify() }
        try FileManager.default.removeItem(at: asset)
        #expect(throws: (any Error).self) { try fixture.verify() }
    }

    @Test func rejectsSymlinkToAnExactAsset() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let asset = fixture.model.appendingPathComponent("README.md")
        let destination = fixture.root.appendingPathComponent("alternate-README.md")
        try FileManager.default.moveItem(at: asset, to: destination)
        try FileManager.default.createSymbolicLink(at: asset, withDestinationURL: destination)
        #expect(throws: (any Error).self) { try fixture.verify() }
    }

    @Test(arguments: ["size", "max_image_size"])
    func rejectsMismatchedImageGeometry(field: String) throws {
        let fixture = try Fixture(processorOverrides: [field: ["longest_edge": 1024]])
        defer { fixture.remove() }
        #expect(throws: (any Error).self) { try fixture.verify() }
    }

    @Test func rejectsMismatchedImageSequenceLength() throws {
        let fixture = try Fixture(imageSequenceLength: 32)
        defer { fixture.remove() }
        #expect(throws: (any Error).self) { try fixture.verify() }
    }

    @Test func requiresOnlyThePinnedEndToken() throws {
        try PinnedDocumentAssets.verifyEndTokens([100257])
        #expect(throws: (any Error).self) { try PinnedDocumentAssets.verifyEndTokens([]) }
        #expect(throws: (any Error).self) { try PinnedDocumentAssets.verifyEndTokens([100256]) }
        #expect(throws: (any Error).self) { try PinnedDocumentAssets.verifyEndTokens([100257, 100256]) }
    }
}
