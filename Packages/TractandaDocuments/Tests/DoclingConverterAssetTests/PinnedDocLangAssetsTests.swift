import Foundation
import Testing
import TractandaClient

@testable import TractandaDocumentConverter

struct PinnedDocLangAssetsTests {
    @Test(arguments: [DocumentModelProfile.granite500mV2, .granite2bV2])
    func rejectsForeignAndModifiedFiles(profile: DocumentModelProfile) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = [
            "chat_template.jinja", "config.json", "generation_config.json", "model.safetensors",
            "processor_config.json", "tokenizer.json", "tokenizer_config.json",
        ]
        let entries = try names.map { name -> [String: Any] in
            let data = Data(name.utf8)
            try data.write(to: root.appendingPathComponent(name))
            return ["file": name, "bytes": data.count, "sha256": sha256(data)]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "revision": profile.modelRevision, "files": entries,
        ])
        let manifest = try JSONDecoder().decode(PinnedDocLangAssets.self, from: data)
        var last: (Int64, Int64)?
        try manifest.verify(in: root, revision: profile.modelRevision) { last = ($0, $1) }
        #expect(last?.0 == last?.1)
        #expect(throws: (any Error).self) { try manifest.verify(in: root, revision: "other") }
        let extra = root.appendingPathComponent("adapter_config.json")
        try Data().write(to: extra)
        #expect(throws: (any Error).self) { try manifest.verify(in: root, revision: profile.modelRevision) }
        try FileManager.default.removeItem(at: extra)
        let token = root.appendingPathComponent("tokenizer.json")
        let alternate = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: alternate) }
        try FileManager.default.moveItem(at: token, to: alternate)
        try FileManager.default.createSymbolicLink(at: token, withDestinationURL: alternate)
        #expect(throws: (any Error).self) { try manifest.verify(in: root, revision: profile.modelRevision) }
        try FileManager.default.removeItem(at: token)
        try FileManager.default.moveItem(at: alternate, to: token)
        try Data(repeating: 0, count: "config.json".utf8.count).write(
            to: root.appendingPathComponent("config.json"))
        #expect(throws: (any Error).self) { try manifest.verify(in: root, revision: profile.modelRevision) }
    }
}
