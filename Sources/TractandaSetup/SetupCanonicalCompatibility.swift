import Foundation
import TractandaCore

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

enum SetupCanonicalPublishing {
    static let readerFence = "tractanda.personal-feature-fence.v1"
    static let contextualReaderFence = CanonicalFormatSupport.contextualPagesReaderFence

    /// The pre-unpack peer contract describes formats a binary upgrade authorizes
    /// immediately. Its manifest separately retains every format it can ever publish.
    static func initialPackageSupport(
        _ installed: CanonicalFormatSupport, version: String
    ) throws -> CanonicalFormatSupport {
        let contextual = CanonicalFormatSupport.contextualPages
        let readsContextual = installed.capabilities.contains(contextual)
        guard readsContextual == installed.capabilities.contains(contextualReaderFence),
            readsContextual == installed.writeCapabilities.contains(contextual),
            !installed.writeCapabilities.contains(contextualReaderFence)
        else { throw SetupError("Invalid contextual page reader-first package profile.") }
        if version == SetupDocTagsPackageTransition.target {
            guard !readsContextual, !installed.capabilities.contains(readerFence),
                installed.writeCapabilities.contains(CanonicalFormatSupport.extendedDocTags)
            else { throw SetupError("The frozen .22 package requires its full DocTags reader and writer.") }
            return installed
        }
        var gated: Set<String> = []
        if readsContextual { gated.insert(contextual) }
        if installed.capabilities.contains(readerFence) {
            guard installed.writeCapabilities.contains(CanonicalFormatSupport.extendedDocTags),
                !installed.writeCapabilities.contains(readerFence)
            else { throw SetupError("Invalid reader-first package profile.") }
            gated.insert(CanonicalFormatSupport.extendedDocTags)
        }
        guard !gated.isEmpty else { return installed }
        return CanonicalFormatSupport(
            readerLevel: installed.readerLevel, writerLevel: installed.writerLevel,
            read: installed.read, write: installed.write, capabilities: installed.capabilities,
            writeCapabilities: installed.writeCapabilities.filter { !gated.contains($0) })
    }
}

extension SetupEngine {
    func verifiedCanonicalSupport(release: URL, expectedDigest: String) throws -> CanonicalFormatSupport {
        guard try sha256(release.appendingPathComponent("bundle-manifest.json")) == expectedDigest else {
            throw SetupError("Canonical reader declaration differs from the owned release receipt.")
        }
        let manifest = try verifyBundle(at: release)
        return manifest.canonicalFormats ?? .legacy
    }
    private func canonicalOwnerUID(_ root: URL) throws -> UInt32 {
        if trustedOwnership {
            return try SystemAccountDirectory().user(named: roots.platform.serviceUser).uid
        }
        guard
            let owner = try FileManager.default.attributesOfItem(atPath: root.path)[.ownerAccountID]
                as? NSNumber
        else {
            throw SetupError("Canonical root ownership proof is unavailable.")
        }
        return owner.uint32Value
    }
    /// The candidate/previous service is stopped. A missing requirement is never guessed.
    func quiescentCanonicalRequirement(_ receipt: InstallationReceipt) throws -> CanonicalReaderRequirement {
        let root = URL(fileURLWithPath: receipt.store).resolvingSymlinksInPath()
        let uid = try canonicalOwnerUID(root)
        return try CanonicalReaderRequirement.withWriterLock(root: root, ownerUID: uid) {
            try ItemStore.personalWorkgroupUpgradeRequirement(root: root, ownerUID: uid)
        }
    }
    func requireCanonicalReader(_ receipt: InstallationReceipt, quiescent: Bool) throws {
        let support = try verifiedCanonicalSupport(
            release: URL(fileURLWithPath: receipt.release), expectedDigest: receipt.manifestSHA256)
        let root = URL(fileURLWithPath: receipt.store).resolvingSymlinksInPath()
        try ItemStore.verifyPersonalWorkgroupRoot(root: root, ownerUID: canonicalOwnerUID(root))
        let required: CanonicalReaderRequirement
        if quiescent {
            required = try quiescentCanonicalRequirement(receipt)
        } else {
            guard
                let proof = try CanonicalReaderRequirement.load(root: root, ownerUID: canonicalOwnerUID(root))
            else {
                throw SetupError(
                    "Canonical reader proof is missing; stop the writer and retry with a compatible installer."
                )
            }
            required = proof
        }
        try support.require(required)
    }
    /// Guard a global client link against both durable data and every active writer's possible
    /// future formats. Installer lock serializes registration changes; writers need not stop.
    func requireSharedClientReader(_ release: String, excludingStoppedInstance: String? = nil) throws {
        let receipts = try installationReceipts().filter { $0.state != .removed }
        guard let owner = receipts.first(where: { $0.releases[release] != nil }),
            let digest = owner.releases[release]
        else {
            throw SetupError("Shared client reader is not an owned release.")
        }
        let reader = try verifiedCanonicalSupport(
            release: URL(fileURLWithPath: release), expectedDigest: digest)
        for receipt in receipts {
            if receipt.instance == excludingStoppedInstance {
                let running = try serviceBackend.isRunning(receipt.instance)
                guard !running, !exists(definitionURL(receipt.instance)) else {
                    throw SetupError(
                        "Uninstall target must be stopped and deregistered before shared client retargeting.")
                }
                continue
            }
            let root = URL(fileURLWithPath: receipt.store).resolvingSymlinksInPath()
            try ItemStore.verifyPersonalWorkgroupRoot(root: root, ownerUID: canonicalOwnerUID(root))
            guard
                let proof = try CanonicalReaderRequirement.load(root: root, ownerUID: canonicalOwnerUID(root))
            else {
                throw SetupError("Shared client rollback blocked by missing store compatibility proof.")
            }
            try reader.require(proof)
            let running = try serviceBackend.isRunning(receipt.instance)
            if receipt.state == .active || receipt.definitionSHA256 != nil || running {
                guard receipt.definitionSHA256 != nil else {
                    throw SetupError("Running writer declaration cannot be bound to an owned registration.")
                }
                let writer = try verifiedCanonicalSupport(
                    release: URL(fileURLWithPath: receipt.release), expectedDigest: receipt.manifestSHA256)
                try verifyRegistration(receipt)
                try reader.requireWriter(writer)
            }
        }
    }
    func verifyCanonicalReadiness(_ receipt: InstallationReceipt, info: [String: Any]) throws {
        let expected = try verifiedCanonicalSupport(
            release: URL(fileURLWithPath: receipt.release), expectedDigest: receipt.manifestSHA256)
        let observed: CanonicalFormatSupport
        if let object = info["canonicalFormats"] {
            observed = try JSONDecoder().decode(
                CanonicalFormatSupport.self, from: JSONSerialization.data(withJSONObject: object))
        } else {
            observed = .legacy
        }
        guard observed == expected else {
            throw SetupError("Runtime canonical format support differs from the signed bundle.")
        }
        let current = CanonicalFormatSupport.personalWorkgroup
        let absentContextual = Set([
            CanonicalFormatSupport.contextualPages, CanonicalFormatSupport.contextualPagesReaderFence,
        ]).subtracting(expected.capabilities)
        let active = CanonicalFormatSupport(
            readerLevel: current.readerLevel, writerLevel: current.writerLevel,
            read: current.read, write: current.write,
            capabilities: current.capabilities.filter { !absentContextual.contains($0) },
            writeCapabilities: current.writeCapabilities.filter { !absentContextual.contains($0) })
        guard info["persistenceProfile"] as? String == "personal-workgroup",
            let clustering = info["clustering"] as? [String: Any],
            let clusteringState = clustering["state"] as? String,
            ["standalone", "configured"].contains(clusteringState),
            clustering["profile"] as? String == "tractanda.personal-sync.v1",
            let activeObject = info["activeCanonicalFormats"],
            try JSONDecoder().decode(
                CanonicalFormatSupport.self,
                from: JSONSerialization.data(withJSONObject: activeObject)) == active
        else {
            throw SetupError("Runtime personal/workgroup profile or active capability declaration differs.")
        }
        try requireCanonicalReader(receipt, quiescent: false)
    }
    func blockCanonicalRollback(_ receipt: inout InstallationReceipt, error: Error) throws {
        _ = removeOwnedRegistration(definitionURL(receipt.instance), expectedSHA256: receipt.definitionSHA256)
        _ = removeOwnedRegistration(
            embeddingDefinitionURL(receipt.instance), expectedSHA256: receipt.embeddingDefinitionSHA256)
        receipt.state = .preparing
        receipt.definitionSHA256 = nil
        receipt.embeddingDefinitionSHA256 = nil
        receipt.recoveryReason =
            "Canonical reader rollback blocked. Keep data/backups intact and retry with a compatible reader. "
            + error.localizedDescription
        try writeReceipt(receipt)
    }
}
