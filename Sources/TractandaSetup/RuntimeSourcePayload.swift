import Crypto
import Foundation

/// Execution provenance is separate from the document format and model recipe.
public struct RuntimeSourcePayload: Codable, Equatable, Sendable {
    public let schema: String
    public let vmlxRevision: String
    public let mlxRevision: String
    public let runtimeCodeSHA256: String
    public let executionSHA256: String
    public let sourceReceiptSHA256: String
    public let sourceManifestPath: String
    public let sourceManifestSHA256: String
    public let qualificationSHA256: String

    struct Admissions: Decodable {
        struct Entry: Decodable {
            let component: String
            let platform: String
            let arch: String
            let runtimeCodeSHA256: String
            let executionSHA256: String
            let qualificationSHA256: String
        }
        let schema: String
        let entries: [Entry]
    }

    func validate(files: [BundleManifest.File]) throws {
        guard schema == "tractanda.runtime-source-payload.v1",
            [vmlxRevision, mlxRevision].allSatisfy({ value in
                value.utf8.count == 40
                    && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }),
            [
                runtimeCodeSHA256, executionSHA256, sourceReceiptSHA256, sourceManifestSHA256,
                qualificationSHA256,
            ].allSatisfy(SetupPackageCompatibility.isDigest),
            sourceManifestPath.hasPrefix("licenses/RuntimeSources/")
        else { throw SetupError("Invalid selected runtime source descriptor.") }
        try BundleManifest.validateRelativePath(sourceManifestPath)
        guard
            files.contains(where: {
                $0.path == sourceManifestPath && $0.sha256 == sourceManifestSHA256
                    && $0.size > 0 && $0.size <= 1024 * 1024
            })
        else {
            throw SetupError("Selected runtime source manifest is missing or changed.")
        }
    }

    func requireAdmission(component: String, platform: String? = nil, arch: String? = nil) throws {
        guard qualificationSHA256 != String(repeating: "0", count: 64),
            let url = Bundle.module.url(forResource: "runtime-source-admissions", withExtension: "json"),
            let data = try? Data(contentsOf: url), data.count <= 1024 * 1024,
            let admissions = try? JSONDecoder().decode(Admissions.self, from: data),
            admissions.schema == "tractanda.runtime-source-admissions.v1",
            admissions.entries.contains(where: {
                $0.component == component && $0.runtimeCodeSHA256 == runtimeCodeSHA256
                    && $0.executionSHA256 == executionSHA256
                    && $0.qualificationSHA256 == qualificationSHA256
                    && (platform == nil || $0.platform == platform) && (arch == nil || $0.arch == arch)
            })
        else {
            throw SetupError("Selected runtime requires focused qualification and finite package admission.")
        }
    }
}

extension RuntimeSourcePayload {
    func verifyManifest(at bundle: URL) throws {
        let path = bundle.appendingPathComponent(sourceManifestPath)
        let data = try Data(contentsOf: path)
        guard data.count <= 1024 * 1024,
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sourceManifestSHA256,
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["schema"] as? String == "tractanda.vmlx-public-source.v1",
            object["revision"] as? String == vmlxRevision,
            object["captureReceiptSHA256"] as? String == sourceReceiptSHA256,
            object["runtimeCodeSHA256"] as? String == runtimeCodeSHA256,
            let tree = object["tree"] as? String, tree.utf8.count == 40,
            let submodules = object["submodules"] as? [[String: String]],
            let behavior = object["behaviorSources"] as? [[String: String]],
            submodules.contains(where: { $0["path"] == "Source/Cmlx/mlx" && $0["revision"] == mlxRevision })
        else { throw SetupError("Selected runtime source manifest metadata differs.") }
        let stable: [String: Any] = [
            "runtimeCodeSHA256": runtimeCodeSHA256,
            "behaviorSources": behavior.sorted { ($0["path"] ?? "") < ($1["path"] ?? "") },
        ]
        let canonical = try JSONSerialization.data(
            withJSONObject: stable, options: [.sortedKeys, .withoutEscapingSlashes])
        guard SHA256.hash(data: canonical).map({ String(format: "%02x", $0) }).joined() == executionSHA256
        else {
            throw SetupError("Selected runtime execution source differs from its qualified commitment.")
        }
    }
}
