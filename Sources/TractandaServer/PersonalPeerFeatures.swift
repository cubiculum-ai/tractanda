import Foundation
import TractandaClient
import TractandaCore
import TractandaPeerTransport

extension PersonalPeerRuntime {
    func requireFeatureProtocol(_ generation: PersonalPeerProtocol) async throws {
        guard generation != .rolling else { return }
        let status = try await coordinator.personalFeatureStatus()
        let expected: [String] = generation == .legacyDocTags ? [CanonicalFormatSupport.extendedDocTags] : []
        guard status.enabled == expected else {
            throw TractandaError(
                "incompatiblePeer", "Legacy peer writes differ from the current cluster feature contract.")
        }
    }

    func featureReport(_ identity: PersonalSyncIdentity) async throws -> Data {
        struct Member: Encodable {
            let replicaID: String
            let hostname: String
            let observation: String
            let installed: [String]?
            let enabled: [String]?
        }
        struct Report: Encodable {
            let local: PersonalFeatureStatus
            let members: [Member]
        }
        let local = try await coordinator.personalFeatureStatus()
        var members: [Member] = []
        if let membership = identity.membership {
            let digest = try membership.digest
            for member in membership.members {
                var observation: String
                var installed: [String]?
                var enabled: [String]?
                if member.replicaID == identity.replicaID {
                    observation = "local"
                    installed = local.installed
                    enabled = local.enabled
                } else {
                    switch try await observedFeatureProtocol(member.replicaID, membership: digest) {
                    case .rolling:
                        do {
                            let bytes = try await featureControlRequest(
                                member.replicaID, membership: digest, .init("personal.features.state"))
                            let state = try JSON.decode(PersonalFeatureStatus.self, bytes)
                            try verifyMember(
                                state, replica: member.replicaID, store: local.storeID, membership: digest)
                            observation = "featureAware"
                            installed = state.installed
                            enabled = state.enabled
                        } catch is CancellationError { throw CancellationError() } catch {
                            observation = "stateUnavailable"
                        }
                    case .legacyBaseline:
                        observation = "legacyBaseline"
                        installed = []
                        enabled = []
                    case .legacyDocTags:
                        observation = "legacyDocTags"
                        installed = [CanonicalFormatSupport.extendedDocTags]
                        enabled = installed
                    case nil: observation = "offlineOrUnknown"
                    }
                }
                members.append(
                    Member(
                        replicaID: member.replicaID, hostname: member.hostname, observation: observation,
                        installed: installed, enabled: enabled))
            }
        }
        return try JSON.encode(Report(local: local, members: members))
    }

    private func verifyMember(
        _ status: PersonalFeatureStatus, replica: String, store: String, membership: String
    ) throws {
        guard status.storeID == store, status.replicaID == replica, status.membershipDigest == membership,
            Set(status.enabled).isSubset(of: status.installed)
        else {
            throw TractandaError(
                "incompatiblePeer", "Peer feature state differs from its authenticated membership.")
        }
    }

    func enableClusterFeature(
        _ feature: String, identity: PersonalSyncIdentity, uid: UInt32, budget: JMAPReplyBudget?
    ) async throws
        -> Data
    {
        if try await coordinator.committedPersonalFeature(feature) != nil {
            // The durable decision survives ordinary membership changes. A prepared
            // member that missed its delivery learns it on the next authenticated pull.
            return try JSON.encode(await coordinator.personalFeatureStatus())
        }
        let proposal = try await coordinator.personalFeatureProposal(feature, forUID: uid)
        let peers = proposal.replicaIDs.filter { $0 != identity.replicaID }
        // Probe the entire cohort without changing any reader floor. An offline or old
        // member defers an enable request while ordinary old-format writes continue.
        for replica in peers {
            let bytes = try await featureControlRequest(
                replica, membership: proposal.configurationDigest, .init("personal.features.state"))
            let state = try JSON.decode(PersonalFeatureStatus.self, bytes)
            try verifyMember(
                state, replica: replica, store: proposal.storeID, membership: proposal.configurationDigest)
            let pending = state.pendingProposals.first { $0.feature == feature }
            guard state.installed.contains(feature), pending == nil || pending == proposal else {
                throw TractandaError("incompatiblePeer", "Member \(replica) cannot prepare this feature.")
            }
        }
        budget?.markDomainOperationBegan()
        var votes = [try await coordinator.personalFeatureVote(proposal, forUID: uid)]
        let prepare = PeerExchangeRequest(
            "personal.features.prepare", ["proposal": .bytes(try JSON.encode(proposal))])
        for replica in peers {
            let bytes = try await featureControlRequest(
                replica, membership: proposal.configurationDigest, prepare)
            let vote = try JSON.decode(PersonalFeatureVote.self, bytes)
            guard vote.replicaID == replica, vote.proposal == proposal else {
                throw TractandaError(
                    "incompatiblePeer", "Feature preparation response differs from its authenticated member.")
            }
            votes.append(vote)
        }
        let decision = try PersonalFeatureDecision(proposal: proposal, votes: votes)
        let state = try await coordinator.personalFeatureCommit(decision, forUID: uid)
        let commit = PeerExchangeRequest(
            "personal.features.commit", ["decision": .bytes(try JSON.encode(decision))])
        for replica in peers {
            let bytes = try await featureControlRequest(
                replica, membership: proposal.configurationDigest, commit)
            let ack = try JSON.decode(PersonalFeatureStatus.self, bytes)
            try verifyMember(
                ack, replica: replica, store: proposal.storeID, membership: proposal.configurationDigest)
            guard ack.enabled.contains(feature),
                !ack.pendingProposals.contains(where: { $0.feature == feature })
            else {
                throw TractandaError("incompatiblePeer", "Member \(replica) has yet to confirm activation.")
            }
        }
        return try JSON.encode(state)
    }

    /// Decisions precede inventory on reconnect. A durable decision can be relayed by
    /// another current member if the machine which initiated activation is offline.
    func reconcileFeatures(_ connection: PersonalPeerConnection, binding: PeerExchangeBinding) async throws {
        let remote = try JSON.decode(
            PersonalFeatureStatus.self, await connection.request(.init("personal.features.state")).get())
        try verifyMember(
            remote, replica: binding.remoteReplicaID, store: binding.storeID,
            membership: binding.configurationDigest)
        var local = try await coordinator.personalFeatureStatus()
        try verifyMember(
            local, replica: binding.localReplicaID, store: binding.storeID,
            membership: binding.configurationDigest)
        for pending in local.pendingProposals
        where remote.enabled.contains(pending.feature)
            && !remote.pendingProposals.contains(where: { $0.feature == pending.feature })
        {
            let decision = try await connection.request(
                .init("personal.features.decision", ["feature": .text(pending.feature)])
            ).get()
            local = try JSON.decode(
                PersonalFeatureStatus.self,
                await coordinator.personalPeerRequest(
                    binding, request: .init("personal.features.commit", ["decision": .bytes(decision)])))
        }
        var other = remote
        for pending in remote.pendingProposals
        where local.enabled.contains(pending.feature)
            && !local.pendingProposals.contains(where: { $0.feature == pending.feature })
        {
            let decision = try await coordinator.personalPeerRequest(
                binding, request: .init("personal.features.decision", ["feature": .text(pending.feature)]))
            other = try JSON.decode(
                PersonalFeatureStatus.self,
                await connection.request(
                    .init("personal.features.commit", ["decision": .bytes(decision)])
                ).get())
            try verifyMember(
                other, replica: binding.remoteReplicaID, store: binding.storeID,
                membership: binding.configurationDigest)
        }
        guard Set(local.enabled) == Set(other.enabled) else {
            throw TractandaError(
                "incompatiblePeer", "Synchronize the cluster feature decision before starting an inventory.")
        }
    }
}
