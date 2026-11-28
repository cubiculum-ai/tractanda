extension ItemStore {
    package func personalFeatureStatus() throws -> PersonalFeatureStatus {
        try personalFeatureStatus(identity: personalSyncIdentity())
    }

    package func proposalForPersonalFeature(_ feature: String) throws -> PersonalFeatureProposal {
        let descriptor = try PersonalFeatureState.feature(feature)
        guard descriptor.isInstalled(in: canonicalFormats) else {
            throw PersonalFeatureState.failure(
                "Install support for this canonical feature before preparing it.")
        }
        let identity = try personalFeatureActivationIdentity()
        guard let membership = identity.membership else {
            throw PersonalFeatureState.failure("Feature proposal requires current membership.")
        }
        return try PersonalFeatureProposal(membership: membership, feature: feature)
    }

    /// Called by the local administrator workflow or its authenticated peer counterpart.
    /// The state and the rollback fence are durable before this replica can vote.
    package func preparePersonalFeature(_ proposal: PersonalFeatureProposal) throws -> PersonalFeatureVote {
        let feature = try PersonalFeatureState.feature(proposal.feature)
        guard try proposalForPersonalFeature(proposal.feature) == proposal else {
            throw PersonalFeatureState.failure("Feature proposal names a different current membership.")
        }
        let identity = try personalFeatureActivationIdentity()
        return try PersonalFeatureState.synchronized {
            let retained = try personalFeatureRetained(feature, identity: identity)
            let record: PersonalFeatureState.Record
            if let existing = retained.record {
                guard existing.proposal == proposal else {
                    throw PersonalFeatureState.failure(
                        "This feature already has a different durable proposal.")
                }
                record = existing
            } else {
                record = .init(
                    proposal: proposal, replicaID: identity.replicaID,
                    legacyWrites: retained.enabled, decision: nil)
            }
            try PersonalFeatureState.persist(record, root: root)
            try preparePersonalFeatureReader(feature)
            guard try personalFeatureRetained(feature, identity: identity).record == record else {
                throw PersonalFeatureState.failure("Local feature preparation changed before acknowledgment.")
            }
            return PersonalFeatureVote(proposal: proposal, replicaID: identity.replicaID)
        }
    }

    /// A delayed exact decision can finish a previously prepared replica after reconnect.
    /// A decision already committed here is historical after a later membership removal.
    package func commitPersonalFeature(_ decision: PersonalFeatureDecision) throws -> PersonalFeatureStatus {
        let feature = try PersonalFeatureState.feature(decision.proposal.feature)
        let identity = try personalSyncIdentity()
        let prior = try personalFeatureRetained(feature, identity: identity)
        if let existing = prior.record?.decision {
            guard existing == decision, prior.enabled else {
                throw PersonalFeatureState.failure("This feature already has a different immutable decision.")
            }
            try PersonalFeatureState.confirmDecisionDurability(feature, root: root)
            return try personalFeatureStatus(identity: identity)
        }
        guard try proposalForPersonalFeature(decision.proposal.feature) == decision.proposal else {
            throw PersonalFeatureState.failure("Feature decision names a different current membership.")
        }
        return try PersonalFeatureState.synchronized {
            let retained = try personalFeatureRetained(feature, identity: identity)
            guard let prepared = retained.record, prepared.proposal == decision.proposal,
                prepared.decision == nil || prepared.decision == decision,
                retained.hasFence, retained.hasRequiredCapability
            else {
                throw PersonalFeatureState.failure(
                    "Feature decision requires this replica's exact durable vote.")
            }
            // Reconfirm the marker before exposing a committed decision, including an exact
            // restart retry after a prior metadata rename was visible but not acknowledged.
            try preparePersonalFeatureReader(feature)
            let record = PersonalFeatureState.Record(
                proposal: prepared.proposal, replicaID: prepared.replicaID,
                legacyWrites: prepared.legacyWrites, decision: decision)
            try PersonalFeatureState.persist(record, root: root)
            guard try personalFeatureRetained(feature, identity: identity).record == record else {
                throw PersonalFeatureState.failure("Local feature decision readback changed.")
            }
            return try personalFeatureStatus(identity: identity)
        }
    }

    package func personalFeatureDecision(_ id: String) throws -> PersonalFeatureDecision? {
        let feature = try PersonalFeatureState.feature(id)
        let identity = try personalSyncIdentity()
        let retained = try personalFeatureRetained(feature, identity: identity)
        if retained.enabled, let decision = retained.record?.decision {
            try PersonalFeatureState.confirmDecisionDurability(feature, root: root)
            return decision
        }
        return nil
    }

    func personalFeatureEnrollmentDecisions(_ identity: PersonalSyncIdentity) throws
        -> [PersonalFeatureDecision]?
    {
        let retained = try PersonalFeatureState.loadAll(
            root: root, ownerUID: ownerUID, storeID: identity.storeID, replicaID: identity.replicaID)
        return try PersonalFeatureState.enrollmentDecisions(retained, root: root)
    }

    /// The accepted continuation plan extends an already certified decision to its new target
    /// without changing the original vote set. A fresh target cannot vote in a historical cohort.
    func inheritPersonalFeaturesForEnrollment(_ authorization: PersonalEnrollmentMembershipAuthorization)
        throws
    {
        let plan = authorization.plan
        guard let decisions = plan.featureDecisions else { return }
        try authorization.requireTargetForFeatureInheritance(store: self)
        let identity = try personalSyncIdentity()
        let origin = try PersonalFeatureState.Inheritance(plan)
        try PersonalFeatureState.synchronized {
            for decision in decisions {
                let feature = try PersonalFeatureState.feature(decision.proposal.feature)
                guard feature.isInstalled(in: canonicalFormats),
                    !decision.proposal.replicaIDs.contains(identity.replicaID)
                else { throw PersonalFeatureState.admissionRequired() }
                let record = PersonalFeatureState.Record(
                    proposal: decision.proposal, replicaID: identity.replicaID, legacyWrites: false,
                    decision: decision, inheritance: origin)
                let retained = try personalFeatureRetained(feature, identity: identity)
                if let existing = retained.record {
                    guard existing == record else { throw PersonalFeatureState.admissionRequired() }
                } else {
                    guard isPersonalBaselinePending, identity.membership == nil,
                        !retained.hasRequiredCapability
                    else { throw PersonalFeatureState.admissionRequired() }
                }
                try PersonalFeatureState.persist(record, root: root)
                try preparePersonalFeatureReader(feature)
                let inherited = try personalFeatureRetained(feature, identity: identity)
                guard inherited.record == record, inherited.enabled else {
                    throw PersonalFeatureState.admissionRequired()
                }
            }
        }
    }

    private func personalFeatureRetained(
        _ feature: PersonalFeatureState.Feature, identity: PersonalSyncIdentity
    ) throws -> PersonalFeatureState.Retained {
        try PersonalFeatureState.load(
            feature, root: root, ownerUID: ownerUID, storeID: identity.storeID, replicaID: identity.replicaID)
    }

    private func personalFeatureStatus(identity: PersonalSyncIdentity) throws -> PersonalFeatureStatus {
        let retained = try PersonalFeatureState.loadAll(
            root: root, ownerUID: ownerUID, storeID: identity.storeID, replicaID: identity.replicaID)
        return try PersonalFeatureStatus(
            storeID: identity.storeID, replicaID: identity.replicaID,
            membershipDigest: identity.membership?.digest,
            installed: retained.filter { $0.feature.isInstalled(in: canonicalFormats) }.map(\.feature.id)
                .sorted(),
            enabled: retained.filter(\.enabled).map(\.feature.id).sorted(),
            pendingProposals: retained.compactMap { state in
                guard let record = state.record, record.decision == nil else { return nil }
                return record.proposal
            }.sorted { $0.feature < $1.feature })
    }
}
