import Crypto
import Foundation
import TractandaCore

struct SetupDocTagsPackageTransition: Codable {
    static let source = "0.1.0-poc.21"
    static let target = "0.1.0-poc.22"
    static let capability = "tractanda.document-doctags-code.v1"
    static let preparationFile = "doctags-package-preparation.json"
    static let releaseFile = "doctags-package-release.json"

    struct Participant: Codable {
        let replicaID: String
        let oldManifestSHA256: String
        let newManifestSHA256: String
        let artifactSHA256: String
        let stoppedProofSHA256: String
    }

    struct Release: Codable {
        struct Installed: Codable {
            let replicaID: String
            let manifestSHA256: String
            let installedStoppedProofSHA256: String
        }
        let profile: String
        let cohortID: String
        let preparationSHA256: String
        let participants: [Installed]
    }

    let profile: String
    let cohortID: String
    let transactionID: String
    let instance: String
    let storeID: String
    let replicaID: String
    let membershipSHA256: String
    let participants: [Participant]

    static func decodeCanonical<T: Codable>(_ type: T.Type, bytes: Data) throws -> T {
        let value = try JSONDecoder().decode(type, from: bytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let canonical = bytes.last == 10 ? Data(bytes.dropLast()) : bytes
        guard try encoder.encode(value) == canonical else {
            throw SetupError("Package maintenance evidence has unknown or noncanonical fields.")
        }
        return value
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func validUUID(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString.lowercased() == value
    }

    static func requireTransition(
        _ incoming: SetupPackageCompatibility, original: SetupPackageCompatibility
    ) throws {
        let before = original.canonicalFormats
        let after = incoming.canonicalFormats
        guard original.version == source, incoming.version == target,
            incoming.upgrade == .coordinatedMaintenance,
            incoming.manifestSHA256 != original.manifestSHA256,
            incoming.semanticProfile == original.semanticProfile, incoming.arch == original.arch,
            incoming.embedding == original.embedding,
            incoming.documentExtraction == original.documentExtraction,
            !before.capabilities.contains(capability), !before.writeCapabilities.contains(capability),
            after
                == CanonicalFormatSupport(
                    readerLevel: before.readerLevel, writerLevel: before.writerLevel,
                    read: before.read, write: before.write,
                    capabilities: (before.capabilities + [capability]).sorted(),
                    writeCapabilities: (before.writeCapabilities + [capability]).sorted())
        else { throw SetupError("Package differs from the reviewed coordinated DocTags transition.") }
    }
}

extension SetupEngine {
    func requireDocTagsCohortRelease(
        _ incoming: SetupPackageCompatibility, original: SetupPackageCompatibility
    ) throws {
        typealias Transition = SetupDocTagsPackageTransition
        try Transition.requireTransition(incoming, original: original)
        if trustedOwnership { try requireTrustedAncestry(of: roots.installation) }
        guard let state = try readPackageState(), state.original == original, state.incoming == incoming,
            [.awaitingUnpack, .quiescing, .failed].contains(state.phase)
        else { throw SetupError("Package is missing the protected coordinated pre-unpack commitment.") }
        let preparation = try captureProtectedPackageFile(
            roots.installation.appendingPathComponent(Transition.preparationFile))
        let intent = try Transition.decodeCanonical(Transition.self, bytes: preparation)
        let release = try Transition.decodeCanonical(
            Transition.Release.self,
            bytes: captureProtectedPackageFile(
                roots.installation.appendingPathComponent(Transition.releaseFile)))
        let participants = intent.participants.map(\.replicaID)
        guard intent.profile == "tractanda.doctags-package-preparation.v1",
            release.profile == "tractanda.doctags-package-release.v1",
            Transition.validUUID(intent.cohortID), release.cohortID == intent.cohortID,
            release.preparationSHA256 == Transition.digest(preparation),
            intent.transactionID == state.operationID, state.instances.map(\.name) == [intent.instance],
            state.instances.first?.originalManifestSHA256 == original.manifestSHA256,
            Transition.validUUID(intent.storeID), Transition.validUUID(intent.replicaID),
            SetupPackageCompatibility.isDigest(intent.membershipSHA256),
            (2...256).contains(participants.count), participants == Array(Set(participants)).sorted(),
            release.participants.map(\.replicaID) == participants,
            let local = intent.participants.first(where: { $0.replicaID == intent.replicaID }),
            local.oldManifestSHA256 == original.manifestSHA256,
            local.newManifestSHA256 == incoming.manifestSHA256,
            zip(intent.participants, release.participants).allSatisfy({ planned, installed in
                Transition.validUUID(planned.replicaID)
                    && planned.newManifestSHA256 == installed.manifestSHA256
                    && [
                        planned.oldManifestSHA256, planned.newManifestSHA256, planned.artifactSHA256,
                        planned.stoppedProofSHA256, installed.installedStoppedProofSHA256,
                    ]
                    .allSatisfy(SetupPackageCompatibility.isDigest)
            })
        else {
            throw SetupError(
                "Package activation requires evidence of each stopped member's exact installed payload.")
        }
    }
}
