import Foundation
import TractandaCore

private struct MacCoordinatedUpgradeHold: Decodable {
    let profile: String
    let phase: String
    let instance: String
    let store: String
    let storeID: String
    let predecessorReceiptSHA256: String
    let predecessorManifestSHA256: String
    let candidateManifestSHA256: String
    let installedCohortSHA256: String
}

extension SetupEngine {
    /// In a clustered DocTags upgrade, the package first installs software while the old writer is
    /// stopped. The administrator's protected hold releases Setup only after cohort installation.
    func admitMacCoordinatedUpgrade(
        previous: InstallationReceipt?, manifest: BundleManifest, digest: String, bundle: URL
    ) throws -> Bool {
        guard roots.platform == .macos, let previous, previous.peerRuntimeConfiguration != nil,
            previous.manifestSHA256 != digest, let formats = manifest.canonicalFormats,
            try SetupCanonicalPublishing.initialPackageSupport(formats, version: manifest.version)
                .writeCapabilities.contains(CanonicalFormatSupport.extendedDocTags)
        else { return false }
        let old = try verifiedCanonicalSupport(
            release: URL(fileURLWithPath: previous.release), expectedDigest: previous.manifestSHA256)
        guard !old.capabilities.contains(CanonicalFormatSupport.extendedDocTags) else { return false }

        let directory = roots.installation.appendingPathComponent("coordinated-upgrades")
        let holdURL = directory.appendingPathComponent(previous.instance + ".plist")
        guard exists(holdURL) else {
            throw SetupError("This clustered upgrade requires coordinated maintenance before activation.")
        }
        if trustedOwnership {
            try requireTrustedAncestry(of: directory)
            try requireOwned(directory, uid: 0, directory: true)
            try requireOwned(holdURL, uid: 0, directory: false)
        }
        guard !isLink(holdURL), try fileSize(holdURL) <= 65_536 else {
            throw SetupError("The coordinated upgrade hold is invalid.")
        }
        let hold = try PropertyListDecoder().decode(
            MacCoordinatedUpgradeHold.self, from: Data(contentsOf: holdURL))
        guard hold.profile == "tractanda.macos-coordinated-upgrade.v1", hold.phase == "all-installed",
            hold.instance == previous.instance, hold.store == previous.store,
            hold.predecessorManifestSHA256 == previous.manifestSHA256,
            hold.predecessorReceiptSHA256 == (try sha256(receiptURL(previous.instance))),
            hold.candidateManifestSHA256 == digest,
            SetupPackageCompatibility.isDigest(hold.installedCohortSHA256),
            bundle.resolvingSymlinksInPath().path
                == roots.software.appendingPathComponent("releases")
                .appendingPathComponent(manifest.version + "-" + digest.prefix(12)).path,
            try !serviceBackend.isRunning(previous.instance),
            try !serviceBackend.isRunning(previous.instance, role: .embeddings),
            hold.storeID == (try quiescentCanonicalRequirement(previous)).storeID
        else {
            throw SetupError(
                "The coordinated upgrade hold does not authorize this installed payload and store.")
        }
        return true
    }
}
