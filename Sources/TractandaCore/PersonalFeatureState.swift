import Foundation

/// This fence describes a reader commitment. The local decision separately authorizes writes.
enum PersonalFeatureState {
    struct Feature: Sendable {
        let id: String
        let readerFence: String
        let stateFile: String
        let grandfatherUnrecordedRequirement: Bool

        func isInstalled(in support: CanonicalFormatSupport) -> Bool {
            support.capabilities.contains(readerFence) && support.capabilities.contains(id)
                && support.writeCapabilities.contains(id)
        }
    }

    static let extendedDocTags = Feature(
        id: CanonicalFormatSupport.extendedDocTags, readerFence: "tractanda.personal-feature-fence.v1",
        stateFile: ".personal-feature-doctags.json", grandfatherUnrecordedRequirement: true)
    static let contextualPages = Feature(
        id: CanonicalFormatSupport.contextualPages,
        readerFence: CanonicalFormatSupport.contextualPagesReaderFence,
        stateFile: ".personal-feature-contextual-pages.json", grandfatherUnrecordedRequirement: true)
    static let searchableBlocks = Feature(
        id: CanonicalFormatSupport.searchableBlocks,
        readerFence: CanonicalFormatSupport.searchableBlocksReaderFence,
        stateFile: ".personal-feature-searchable-blocks.json", grandfatherUnrecordedRequirement: true)
    static let docLang = Feature(
        id: CanonicalFormatSupport.docLang, readerFence: CanonicalFormatSupport.docLangReaderFence,
        stateFile: ".personal-feature-doclang.json", grandfatherUnrecordedRequirement: true)
    static let readerFirstPageFeatures = [contextualPages, searchableBlocks, docLang]
    static let registry = [extendedDocTags] + readerFirstPageFeatures
    private static let lock = NSLock()

    static func feature(_ id: String) throws -> Feature {
        guard let feature = registry.first(where: { $0.id == id }) else {
            throw failure("Unknown canonical feature.")
        }
        return feature
    }

    struct Record: Codable, Equatable {
        let proposal: PersonalFeatureProposal
        let replicaID: String
        let legacyWrites: Bool
        let decision: PersonalFeatureDecision?
        let inheritance: Inheritance?

        init(
            proposal: PersonalFeatureProposal, replicaID: String, legacyWrites: Bool,
            decision: PersonalFeatureDecision?, inheritance: Inheritance? = nil
        ) {
            self.proposal = proposal
            self.replicaID = replicaID
            self.legacyWrites = legacyWrites
            self.decision = decision
            self.inheritance = inheritance
        }
    }

    struct Inheritance: Codable, Equatable {
        let operationID: String
        let configurationDigest: String
        let planDigest: String

        init(_ plan: PersonalEnrollmentPlan) throws {
            operationID = plan.operationID
            configurationDigest = try plan.configuration.digest
            planDigest = try plan.digest
        }

        func validate() throws {
            try PersonalSyncValidation.identifier(operationID)
            try PersonalSyncValidation.sha256(configurationDigest)
            try PersonalSyncValidation.sha256(planDigest)
        }
    }

    struct Retained {
        let feature: Feature
        let requirement: CanonicalReaderRequirement
        let record: Record?

        var hasFence: Bool { requirement.capabilities.contains(feature.readerFence) }
        var hasRequiredCapability: Bool { requirement.capabilities.contains(feature.id) }
        var enabled: Bool {
            guard hasRequiredCapability else { return false }
            if let record {
                if record.inheritance != nil { return hasFence && record.decision != nil }
                return record.legacyWrites || record.decision != nil
            }
            return feature.grandfatherUnrecordedRequirement
        }
    }

    /// Serializes detached document floor changes with preparation/commit of first membership.
    static func synchronized<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    static func loadAll(root: URL, ownerUID: UInt32, storeID: String, replicaID: String) throws -> [Retained]
    {
        try registry.map {
            try load($0, root: root, ownerUID: ownerUID, storeID: storeID, replicaID: replicaID)
        }
    }

    static func load(_ feature: Feature, root: URL, ownerUID: UInt32, storeID: String, replicaID: String)
        throws
        -> Retained
    {
        guard let requirement = try CanonicalReaderRequirement.load(root: root, ownerUID: ownerUID),
            requirement.storeID == storeID
        else { throw failure("Retained feature state requires the exact StoreID and reader floor.") }
        let record = try PersonalSyncConfiguration.read(
            Record.self, root: root, name: feature.stateFile, ownerUID: ownerUID)
        let retained = Retained(feature: feature, requirement: requirement, record: record)
        if let record {
            try record.proposal.validate()
            guard record.proposal.feature == feature.id, record.proposal.storeID == storeID,
                record.replicaID == replicaID,
                !record.legacyWrites
                    || (feature.grandfatherUnrecordedRequirement && retained.hasRequiredCapability)
            else { throw failure("Retained feature preparation belongs to another store or replica.") }
            if let inheritance = record.inheritance {
                try inheritance.validate()
                guard record.decision != nil, !record.legacyWrites,
                    !record.proposal.replicaIDs.contains(replicaID)
                else { throw failure("Retained inherited feature is not bound to a fresh replica.") }
                if !retained.hasFence,
                    try PersonalSyncConfiguration.membership(root: root, ownerUID: ownerUID) != nil
                {
                    throw failure("An enrolled replica has lost its inherited reader floor.")
                }
            } else if !record.proposal.replicaIDs.contains(replicaID) {
                throw failure("Retained feature preparation does not include the local replica vote.")
            }
            if let decision = record.decision {
                guard record.inheritance != nil || (retained.hasFence && retained.hasRequiredCapability),
                    decision.proposal == record.proposal
                else { throw failure("Retained feature decision has lost its irreversible reader fence.") }
            }
        }
        guard !retained.hasFence || (retained.hasRequiredCapability && record != nil) else {
            throw failure("Irreversible reader fence is missing its exact feature preparation.")
        }
        return retained
    }

    static func persist(_ record: Record, root: URL) throws {
        let feature = try feature(record.proposal.feature)
        try PersonalSyncConfiguration.write(record, root: root, name: feature.stateFile)
    }

    static func confirmDecisionDurability(_ feature: Feature, root: URL) throws {
        try PersonalSyncConfiguration.confirmDurability(root: root, name: feature.stateFile)
    }

    private static func load(_ feature: Feature, root: URL, ownerUID: UInt32) throws
        -> (PersonalWorkgroupProfile.Record, Retained)
    {
        guard
            let profile = try PersonalWorkgroupProfile.load(root, ownerUID: ownerUID)
                ?? PersonalWorkgroupProfile.load(root, pending: true, ownerUID: ownerUID)
        else { throw failure("Personal feature publication needs a retained personal profile.") }
        return (
            profile,
            try load(
                feature, root: root, ownerUID: ownerUID,
                storeID: profile.storeID, replicaID: profile.replicaID)
        )
    }

    private static func permitsStandalonePublication(
        _ profile: PersonalWorkgroupProfile.Record, _ retained: Retained, root: URL, ownerUID: UInt32
    ) throws -> Bool {
        guard retained.record == nil, profile.initialization != "freshReplicaJoining",
            try PersonalSyncConfiguration.membership(root: root, ownerUID: ownerUID) == nil,
            try CanonicalReaderRequirement.localConfigurationBytes(
                root: root, name: PersonalSyncConfiguration.pendingName, ownerUID: ownerUID,
                maximumBytes: 128 * 1024) == nil,
            try CanonicalReaderRequirement.localConfigurationBytes(
                root: root, name: PersonalSyncConfiguration.baselineName, ownerUID: ownerUID,
                maximumBytes: 128 * 1024) == nil
        else { return false }
        return true
    }

    static func permitsDocumentPublication(
        _ feature: Feature, root: URL, ownerUID: UInt32, support: CanonicalFormatSupport
    ) throws -> Bool {
        guard feature.isInstalled(in: support) else { return false }
        return try synchronized {
            let (profile, retained) = try load(feature, root: root, ownerUID: ownerUID)
            if retained.enabled { return true }
            return try permitsStandalonePublication(profile, retained, root: root, ownerUID: ownerUID)
        }
    }

    static func beforeDocumentPublication(
        _ required: Set<String>,
        root: URL, ownerUID: UInt32, support: CanonicalFormatSupport
    ) throws {
        try synchronized {
            for id in required.sorted() {
                let feature = try feature(id)
                let (profile, retained) = try load(feature, root: root, ownerUID: ownerUID)
                if !retained.enabled,
                    try !permitsStandalonePublication(profile, retained, root: root, ownerUID: ownerUID)
                {
                    throw inactive(feature)
                }
                if retained.record != nil {
                    try confirmDecisionDurability(feature, root: root)
                }
            }
            try CanonicalReaderRequirement.beforeDocumentPlacementPublication(
                root: root, ownerUID: ownerUID, requiredFeatures: required, support: support,
                confirmDurability: true)
        }
    }

    static func requireDocumentFeatures(
        _ required: Set<String>, root: URL, ownerUID: UInt32, incoming: Bool
    ) throws {
        for id in required.sorted() {
            let feature = try feature(id)
            let (_, retained) = try load(feature, root: root, ownerUID: ownerUID)
            guard retained.enabled else {
                if incoming { throw inactive(feature) }
                throw failure("Published pages lack retained activation for \(id).")
            }
        }
    }

    /// Raw selected content deliberately arrives without a previous Store's reader metadata.
    /// Only its initial, explicitly authorized activation may derive a missing standalone floor
    /// from a fully validated archived tree. Established stores always require the retained floor.
    static func reconcileRecoveredDocument(
        _ required: Set<String>,
        root: URL, ownerUID: UInt32, support: CanonicalFormatSupport
    ) throws {
        var missing: Set<String> = []
        for id in required.sorted() {
            let (profile, retained) = try load(feature(id), root: root, ownerUID: ownerUID)
            if retained.enabled { continue }
            guard profile.initialization == "selectedContent",
                try PersonalWorkgroupProfile.load(root, ownerUID: ownerUID) == nil
            else { throw failure("Published pages lack retained activation for \(id).") }
            missing.insert(id)
        }
        if !missing.isEmpty {
            try beforeDocumentPublication(missing, root: root, ownerUID: ownerUID, support: support)
        }
    }

    static func requireMembershipChange(
        _ next: PersonalMembershipConfiguration, from identity: PersonalSyncIdentity, readmission: Bool,
        root: URL, ownerUID: UInt32, enrollment: PersonalEnrollmentPlan? = nil
    ) throws {
        if next == identity.membership && !readmission { return }
        let retained = try loadAll(
            root: root, ownerUID: ownerUID, storeID: identity.storeID, replicaID: identity.replicaID)
        if retained.contains(where: { $0.record != nil && (!$0.enabled || $0.record?.decision == nil) }) {
            throw failure("Finish the pending feature activation before changing its exact membership.")
        }
        if let enrollment {
            guard !readmission, enrollment.configuration == next,
                let decisions = try enrollmentDecisions(retained, root: root),
                decisions == (enrollment.featureDecisions ?? [])
            else { throw admissionRequired() }
            if identity.membership == nil && !decisions.isEmpty {
                let origin = try Inheritance(enrollment)
                guard retained.filter(\.enabled).allSatisfy({ $0.record?.inheritance == origin })
                else { throw admissionRequired() }
            }
            return
        }
        let current = Set(identity.membership?.members.map(\.replicaID) ?? [identity.replicaID])
        if retained.contains(where: \.enabled)
            && (readmission || !Set(next.members.map(\.replicaID)).isSubset(of: current))
        {
            throw admissionRequired()
        }
    }

    static func enrollmentDecisions(_ retained: [Retained], root: URL) throws -> [PersonalFeatureDecision]? {
        var decisions: [PersonalFeatureDecision] = []
        for state in retained where state.enabled || state.record != nil {
            guard state.enabled, let decision = state.record?.decision else { return nil }
            try confirmDecisionDurability(state.feature, root: root)
            decisions.append(decision)
        }
        return decisions.sorted { $0.proposal.feature < $1.proposal.feature }
    }

    static func admissionRequired() -> TractandaError {
        TractandaError(
            "canonicalFeatureAdmissionRequired",
            "New or restored members require verified inherited canonical feature decisions.")
    }

    static func inactive(_ feature: Feature) -> TractandaError {
        TractandaError(
            "canonicalFeatureInactive", "The current workgroup must activate \(feature.id).")
    }

    static func failure(_ detail: String) -> TractandaError {
        TractandaError("canonicalFeatureConflict", detail)
    }
}

package struct PersonalFeatureProposal: Codable, Equatable, Sendable {
    package let storeID: String
    package let configurationDigest: String
    package let feature: String
    package let replicaIDs: [String]
    package let nonce: String

    package init(
        storeID: String, configurationDigest: String, feature: String, replicaIDs: [String], nonce: String
    ) {
        self.storeID = storeID
        self.configurationDigest = configurationDigest
        self.feature = feature
        self.replicaIDs = replicaIDs
        self.nonce = nonce
    }

    init(membership: PersonalMembershipConfiguration, feature: String) throws {
        let digest = try membership.digest
        let replicaIDs = membership.members.map(\.replicaID)
        self.init(
            storeID: membership.storeID, configurationDigest: digest, feature: feature,
            replicaIDs: replicaIDs,
            nonce: Self.nonce(storeID: membership.storeID, digest: digest, feature: feature, ids: replicaIDs))
        try validate()
    }

    private static func nonce(storeID: String, digest: String, feature: String, ids: [String]) -> String {
        PersonalSyncValidation.digest(
            Data(
                (["tractanda.personal-feature-proposal.v1", storeID, digest, feature] + ids)
                    .joined(separator: "\n").utf8))
    }

    package func validate() throws {
        try PersonalSyncValidation.identifier(storeID)
        try PersonalSyncValidation.sha256(configurationDigest)
        _ = try PersonalFeatureState.feature(feature)
        guard (1...256).contains(replicaIDs.count),
            replicaIDs == Array(Set(replicaIDs)).sorted(),
            nonce
                == Self.nonce(
                    storeID: storeID, digest: configurationDigest, feature: feature, ids: replicaIDs)
        else {
            throw PersonalFeatureState.failure("Feature proposal is unsupported or its exact cohort changed.")
        }
        for id in replicaIDs { try PersonalSyncValidation.identifier(id) }
    }
}

package struct PersonalFeatureVote: Codable, Equatable, Sendable {
    package let proposal: PersonalFeatureProposal
    package let replicaID: String

    package init(proposal: PersonalFeatureProposal, replicaID: String) {
        self.proposal = proposal
        self.replicaID = replicaID
    }
}

package struct PersonalFeatureDecision: Codable, Equatable, Sendable {
    package let proposal: PersonalFeatureProposal
    package let votes: [PersonalFeatureVote]

    package init(proposal: PersonalFeatureProposal, votes: [PersonalFeatureVote]) throws {
        try proposal.validate()
        guard votes.count == proposal.replicaIDs.count,
            votes.map(\.replicaID).sorted() == proposal.replicaIDs,
            votes.allSatisfy({ $0.proposal == proposal })
        else {
            throw PersonalFeatureState.failure(
                "A decision needs one exact durable vote from each current replica.")
        }
        self.proposal = proposal
        self.votes = votes.sorted { $0.replicaID < $1.replicaID }
    }

    private enum CodingKeys: String, CodingKey { case proposal, voters }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let proposal = try container.decode(PersonalFeatureProposal.self, forKey: .proposal)
        let voters = try container.decode([String].self, forKey: .voters)
        try self.init(proposal: proposal, votes: voters.map { .init(proposal: proposal, replicaID: $0) })
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(proposal, forKey: .proposal)
        try container.encode(votes.map(\.replicaID), forKey: .voters)
    }
}

package struct PersonalFeatureStatus: Codable, Equatable, Sendable {
    package let storeID: String
    package let replicaID: String
    package let membershipDigest: String?
    package let installed: [String]
    package let enabled: [String]
    package let pendingProposals: [PersonalFeatureProposal]
    package var pending: PersonalFeatureProposal? { pendingProposals.first }

    package init(
        storeID: String, replicaID: String, membershipDigest: String?,
        installed: [String], enabled: [String], pending: PersonalFeatureProposal?
    ) {
        self.init(
            storeID: storeID, replicaID: replicaID, membershipDigest: membershipDigest,
            installed: installed, enabled: enabled, pendingProposals: pending.map { [$0] } ?? [])
    }

    init(
        storeID: String, replicaID: String, membershipDigest: String?,
        installed: [String], enabled: [String], pendingProposals: [PersonalFeatureProposal]
    ) {
        self.storeID = storeID
        self.replicaID = replicaID
        self.membershipDigest = membershipDigest
        self.installed = installed
        self.enabled = enabled
        self.pendingProposals = pendingProposals
    }
}
