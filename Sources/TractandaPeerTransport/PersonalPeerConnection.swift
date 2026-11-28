import Foundation
import NIOCore
import TractandaCore
import TractandaPeerTLS

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

/// Personal wire operations are deliberately disjoint from the historical authority gateway.
package enum PersonalPeerProtocol: Sendable, Equatable {
    case rolling
    case legacyBaseline
    case legacyDocTags

    func capability(for purpose: PersonalEnrollmentTransportPurpose) -> String {
        switch (self, purpose == .memberControl) {
        case (.rolling, true): "tractanda.personal-sync.v5"
        case (.rolling, false): "tractanda.personal-enrollment.v3"
        case (.legacyBaseline, true): "tractanda.personal-sync.v3"
        case (.legacyBaseline, false): "tractanda.personal-enrollment.v1"
        case (.legacyDocTags, true): PersonalPeerJMAP.helloCapability
        case (.legacyDocTags, false): PersonalEnrollmentJMAP.helloCapability
        }
    }
}

extension PersonalEnrollmentTransportPurpose {
    init(_ tlsPurpose: PeerTLSProfile.Purpose) {
        switch tlsPurpose {
        case .peer: self = .memberControl
        case .enrollmentInvitation: self = .invitation
        case .enrollmentContinuation: self = .continuation
        }
    }
}

package struct PersonalPeerOperations: Sendable {
    package let validate: @Sendable (PeerExchangeBinding) async throws -> Void
    package let handle: @Sendable (PeerExchangeBinding, PeerExchangeRequest) async throws -> Data
    package let beforeReady: @Sendable (PeerExchangeBinding) async throws -> Void
    package let transportValidate: (@Sendable (PeerExchangeBinding) async throws -> Void)?
    package let protocolAllowed:
        (
            @Sendable (PeerExchangeBinding, PersonalPeerProtocol, PersonalEnrollmentTransportPurpose)
                async throws -> Void
        )?
    package let enrollmentValidate:
        (@Sendable (PeerExchangeBinding, PersonalEnrollmentTransportPurpose) async throws -> Void)?
    package let enrollmentHandle:
        (
            @Sendable (PeerExchangeBinding, PersonalEnrollmentTransportPurpose, PeerExchangeRequest)
                async throws -> Data
        )?
    package init(
        validate: @escaping @Sendable (PeerExchangeBinding) async throws -> Void,
        handle: @escaping @Sendable (PeerExchangeBinding, PeerExchangeRequest) async throws -> Data,
        beforeReady: @escaping @Sendable (PeerExchangeBinding) async throws -> Void = { _ in },
        enrollmentValidate: (
            @Sendable (PeerExchangeBinding, PersonalEnrollmentTransportPurpose) async throws -> Void
        )? = nil,
        enrollmentHandle: (
            @Sendable (PeerExchangeBinding, PersonalEnrollmentTransportPurpose, PeerExchangeRequest)
                async throws -> Data
        )? = nil,
        transportValidate: (@Sendable (PeerExchangeBinding) async throws -> Void)? = nil,
        protocolAllowed: (
            @Sendable (PeerExchangeBinding, PersonalPeerProtocol, PersonalEnrollmentTransportPurpose)
                async throws -> Void
        )? = nil
    ) {
        self.validate = validate
        self.handle = handle
        self.beforeReady = beforeReady
        self.enrollmentValidate = enrollmentValidate
        self.enrollmentHandle = enrollmentHandle
        self.transportValidate = transportValidate
        self.protocolAllowed = protocolAllowed
    }
    func supportedProtocols(for purpose: PersonalEnrollmentTransportPurpose) -> [PersonalPeerProtocol] {
        guard protocolAllowed != nil else { return [.legacyDocTags] }
        return purpose == .memberControl
            ? [.rolling, .legacyBaseline, .legacyDocTags] : [.rolling, .legacyBaseline]
    }
    func permitsMembershipControl(_ generation: PersonalPeerProtocol) -> Bool {
        // The .22 transport can read/write DocTags but cannot carry inherited decisions.
        protocolAllowed == nil || generation != .legacyDocTags
    }
}

/// Only an authenticated initiator that actually offered a hello can try a different generation.
enum PersonalPeerNegotiationError: Error {
    case helloDeclined
    case localPolicy(TractandaError)
}

package struct PersonalPeerLimits: Sendable {
    package var handshakeSeconds: Double = 86_400
    /// Healthy dispatched work has no implicit wall-clock deadline. Administrators may opt in.
    package var operationSeconds: Double? = nil
    /// Preserve the existing partial-frame idle bound independently of dispatched work.
    package var partialFrameSeconds: Double { operationSeconds ?? 86_400 }
    package init() {}
    package static func configured(environment: [String: String] = ProcessInfo.processInfo.environment) throws
        -> Self
    {
        var value = Self()
        for (name, assign) in [
            ("TRACTANDA_PERSONAL_PEER_HANDSHAKE_SECONDS", true),
            ("TRACTANDA_PERSONAL_PEER_OPERATION_SECONDS", false),
        ] {
            if let text = environment[name] {
                guard let seconds = Double(text) else {
                    throw TractandaError(
                        "invalidConfiguration", "Invalid configured personal peer time budget.")
                }
                if assign { value.handshakeSeconds = seconds } else { value.operationSeconds = seconds }
            }
        }
        try value.validate()
        return value
    }
    package func validate() throws {
        guard handshakeSeconds.isFinite, handshakeSeconds > 0, handshakeSeconds <= 604_800,
            operationSeconds.map({ $0.isFinite && $0 > 0 && $0 <= 604_800 }) ?? true
        else { throw TractandaError("resourceLimit", "Invalid personal peer budgets.") }
    }
}

/// Both ends may issue requests after the symmetric personal capability exchange. Each
/// direction has one bounded outstanding request; no authority declaration can enter Core.
package final class PersonalPeerConnection: Sendable {
    package let ready: EventLoopFuture<PeerExchangeBinding>
    private let channel: any Channel
    private let handler: NIOLoopBound<PersonalPeerHandler>
    package var isActive: Bool { channel.isActive }
    package func uses(_ candidate: any Channel) -> Bool { channel === candidate }
    package var closed: EventLoopFuture<Void> { channel.closeFuture }
    private init(channel: any Channel, handler: PersonalPeerHandler) {
        self.channel = channel
        self.handler = NIOLoopBound(handler, eventLoop: channel.eventLoop)
        ready = handler.ready.futureResult
    }
    package static func install(
        on channel: any Channel, pairing: PeerPairing, operations: PersonalPeerOperations,
        limits: PersonalPeerLimits = .init(), offering offered: PersonalPeerProtocol? = nil
    ) -> EventLoopFuture<PersonalPeerConnection> {
        do { try limits.validate() } catch { return channel.eventLoop.makeFailedFuture(error) }
        return configureKeepalive(on: channel).flatMap {
            pairing.tls.install(on: channel) { _ in }
        }.flatMap {
            channel.eventLoop.submit {
                let handler = PersonalPeerHandler(
                    pairings: [pairing.tls.profile.pairingID: pairing], operations: operations,
                    limits: limits, loop: channel.eventLoop, offered: offered)
                try channel.pipeline.syncOperations.addHandler(handler)
                return PersonalPeerConnection(channel: channel, handler: handler)
            }
        }
    }
    package static func install(
        on channel: any Channel, responder: PeerExchangeResponder,
        operations: PersonalPeerOperations, limits: PersonalPeerLimits = .init()
    ) -> EventLoopFuture<PersonalPeerConnection> {
        do { try limits.validate() } catch { return channel.eventLoop.makeFailedFuture(error) }
        return configureKeepalive(on: channel).flatMap {
            responder.tls.install(on: channel) { _ in }
        }.flatMap {
            channel.eventLoop.submit {
                let handler = PersonalPeerHandler(
                    pairings: responder.pairings, operations: operations, limits: limits,
                    loop: channel.eventLoop)
                try channel.pipeline.syncOperations.addHandler(handler)
                return PersonalPeerConnection(channel: channel, handler: handler)
            }
        }
    }
    private static func configureKeepalive(on channel: any Channel) -> EventLoopFuture<Void> {
        // Embedded channels have no kernel socket. A Unix-domain SocketChannel is also an
        // option provider, but rejects TCP options. Read the actual socket family because
        // outgoing channels may not yet have cached local/remote addresses during installation.
        guard channel is any SocketOptionProvider else { return channel.eventLoop.makeSucceededVoidFuture() }
        #if canImport(Darwin)
            let idleOption = TCP_KEEPALIVE
        #else
            let idleOption = TCP_KEEPIDLE
        #endif
        return channel.eventLoop.submit {
            try channel.pipeline.syncOperations.withUnsafeTransportIfAvailable(
                of: NIOBSDSocket.Handle.self
            ) { handle in
                var address = sockaddr_storage()
                var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let result = withUnsafeMutablePointer(to: &address) { storage in
                    storage.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                        getsockname(handle, pointer, &length)
                    }
                }
                guard result == 0 else { throw IOError(errnoCode: errno, reason: "getsockname") }
                return Int32(address.ss_family) == AF_UNIX
            } ?? false
        }.flatMap { isUnixDomain in
            if isUnixDomain { return channel.eventLoop.makeSucceededVoidFuture() }
            // Allow at least 240 seconds after the first unanswered probe. A responsive TCP peer
            // can keep an operation in flight for as long as it needs.
            return channel.setOption(.tcpOption(.init(rawValue: idleOption)), value: 60).flatMap {
                channel.setOption(.tcpOption(.init(rawValue: TCP_KEEPINTVL)), value: 30)
            }.flatMap {
                channel.setOption(.tcpOption(.init(rawValue: TCP_KEEPCNT)), value: 9)
            }.flatMap {
                channel.setOption(.socketOption(.so_keepalive), value: 1)
            }
        }
    }
    package func request(_ request: PeerExchangeRequest) -> EventLoopFuture<Data> {
        let handler = handler
        return channel.eventLoop.flatSubmit {
            do { return try handler.value.request(request) } catch {
                return self.channel.eventLoop.makeFailedFuture(error)
            }
        }
    }
    package func peerProtocol() -> EventLoopFuture<PersonalPeerProtocol> {
        let handler = handler
        return ready.flatMapThrowing { _ in
            guard let negotiated = handler.value.negotiated else {
                throw TractandaError("incompatiblePeer", "Personal peer protocol is unavailable.")
            }
            return negotiated
        }
    }
    /// Withdraw this authenticated context without discarding an already accepted reply.
    /// A real disconnect or explicit close still cancels immediately.
    package func closeAfterReplyFlush() -> EventLoopFuture<Void> {
        let handler = handler
        channel.eventLoop.execute { handler.value.retire() }
        return channel.closeFuture
    }
    package func close() -> EventLoopFuture<Void> { channel.close() }
}

struct PersonalPeerHello: Codable, Equatable {
    let capability: String
    let storeID: String
    let senderReplicaID: String
    let receiverReplicaID: String
    let pairingID: String
    let configurationDigest: String
    init(
        _ binding: PeerExchangeBinding, purpose: PersonalEnrollmentTransportPurpose = .memberControl,
        generation: PersonalPeerProtocol = .legacyDocTags,
        remote: Bool = false
    ) {
        capability = generation.capability(for: purpose)
        storeID = binding.storeID
        senderReplicaID = remote ? binding.remoteReplicaID : binding.localReplicaID
        receiverReplicaID = remote ? binding.localReplicaID : binding.remoteReplicaID
        pairingID = binding.pairingID
        configurationDigest = binding.configurationDigest
    }

    static func accepts(
        _ data: Data, binding: PeerExchangeBinding, purpose: PersonalEnrollmentTransportPurpose
    )
        throws -> Bool
    {
        try generation(data, binding: binding, purpose: purpose, permitted: [.legacyDocTags]) != nil
    }
    static func generation(
        _ data: Data, binding: PeerExchangeBinding, purpose: PersonalEnrollmentTransportPurpose,
        permitted: [PersonalPeerProtocol]
    ) throws -> PersonalPeerProtocol? {
        guard data.count <= 4096 else { return nil }
        let decoded = try JSON.decode(Self.self, data)
        guard try JSON.encode(decoded) == data else { return nil }
        return permitted.first { generation in
            decoded == Self(binding, purpose: purpose, generation: generation, remote: true)
        }
    }
}

private struct PersonalPeerFailure: Codable {
    let code: String
    let message: String
}

private final class PersonalPeerHandler: ChannelDuplexHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer
    let ready: EventLoopPromise<PeerExchangeBinding>
    private let pairings: [String: PeerPairing]
    private let operations: PersonalPeerOperations
    private let limits: PersonalPeerLimits
    private let offered: PersonalPeerProtocol?
    private(set) var negotiated: PersonalPeerProtocol?
    private var context: ChannelHandlerContext?
    private var input: ByteBuffer?
    private var binding: PeerExchangeBinding?
    private var purpose: PersonalEnrollmentTransportPurpose = .memberControl
    private var remoteHello: Data?
    private var authenticated = false
    private var helloSent = false
    private var established = false
    private var failed = false
    private var retiring = false
    private var replyFlushes = 0
    private var inboundID: UInt64 = 0
    private var outboundID: UInt64 = 0
    private var pending: (UInt64, PeerExchangeRequest, EventLoopPromise<Data>)?
    private var inboundTask: Task<Void, Never>?
    private var attachTask: Task<Void, Never>?
    private var readinessTask: Task<Void, Never>?
    private var handshakeTimer: Scheduled<Void>?
    private var inboundTimer: Scheduled<Void>?
    private var outboundTimer: Scheduled<Void>?
    private var frameTimer: Scheduled<Void>?

    init(
        pairings: [String: PeerPairing], operations: PersonalPeerOperations,
        limits: PersonalPeerLimits, loop: any EventLoop, offered: PersonalPeerProtocol? = nil
    ) {
        self.pairings = pairings
        self.operations = operations
        self.limits = limits
        self.offered = offered
        ready = loop.makePromise()
    }
    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
        handshakeTimer = context.eventLoop.scheduleTask(
            in: .nanoseconds(Int64(limits.handshakeSeconds * 1_000_000_000))
        ) {
            bound.value.fail(TractandaError("deadlineExceeded", "Personal capability handshake expired."))
        }
    }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard let session = event as? PeerTLSSession else {
            context.fireUserInboundEventTriggered(event)
            return
        }
        guard binding == nil, attachTask == nil, !failed,
            let pairing = pairings[session.profile.pairingID]
        else {
            fail(TractandaError("untrustedPeer", "Unknown or repeated personal peer authentication."))
            return
        }
        do {
            let binding = try pairing.resolve(session, expectedPurpose: pairing.tls.profile.purpose)
            let purpose = PersonalEnrollmentTransportPurpose(pairing.tls.profile.purpose)
            if purpose != .memberControl {
                guard operations.enrollmentValidate != nil, operations.enrollmentHandle != nil else {
                    throw TractandaError("untrustedPeer", "Private enrollment handlers are unavailable.")
                }
            }
            self.purpose = purpose
            self.binding = binding
            let operations = operations
            let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
            let loop = context.eventLoop
            let offered = offer
            guard !binding.localIsInitiator || operations.supportedProtocols(for: purpose).contains(offered)
            else {
                throw TractandaError(
                    "incompatiblePeer", "Personal protocol is unavailable for this TLS purpose.")
            }
            attachTask = Task {
                let result: Result<Void, Error>
                do {
                    if purpose == .memberControl {
                        try await (operations.transportValidate ?? operations.validate)(binding)
                    } else {
                        try await operations.enrollmentValidate!(binding, purpose)
                    }
                    if binding.localIsInitiator {
                        do { try await operations.protocolAllowed?(binding, offered, purpose) } catch let
                            error as TractandaError where error.code == "incompatiblePeer"
                        {
                            throw PersonalPeerNegotiationError.localPolicy(error)
                        }
                    }
                    try Task.checkCancellation()
                    result = .success(())
                } catch { result = .failure(error) }
                loop.execute {
                    let owner = bound.value
                    owner.attachTask = nil
                    guard !owner.failed else { return }
                    do {
                        try result.get()
                        owner.authenticated = true
                        // Initiators always send first. A responder sends its existing hello
                        // only after validated remote hello and runtime channel reservation.
                        if binding.localIsInitiator { try owner.sendHello(binding, generation: offered) }
                        try owner.finishHello()
                    } catch { owner.fail(error) }
                }
            }
        } catch { fail(error) }
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !failed, binding != nil else {
            fail(TractandaError("untrustedPeer", "Personal bytes preceded TLS authentication."))
            return
        }
        var incoming = unwrapInboundIn(data)
        do {
            while incoming.readableBytes > 0 {
                if input == nil {
                    let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
                    frameTimer = context.eventLoop.scheduleTask(
                        in: .nanoseconds(Int64(limits.partialFrameSeconds * 1_000_000_000))
                    ) {
                        bound.value.fail(
                            TractandaError("deadlineExceeded", "Personal partial frame expired."))
                    }
                }
                var frame = input ?? context.channel.allocator.buffer(capacity: 4)
                if frame.readableBytes < 4 {
                    let count = min(4 - frame.readableBytes, incoming.readableBytes)
                    if var bytes = incoming.readSlice(length: count) { frame.writeBuffer(&bytes) }
                    guard frame.readableBytes == 4 else {
                        input = frame
                        return
                    }
                }
                guard let size = frame.getInteger(at: frame.readerIndex, as: UInt32.self),
                    size > 0, size <= (established ? PeerExchangeCodec.maximumFrameBytes : 8192)
                else {
                    throw TractandaError("resourceLimit", "Personal frame exceeds wire bound.")
                }
                let count = min(4 + Int(size) - frame.readableBytes, incoming.readableBytes)
                if var bytes = incoming.readSlice(length: count) { frame.writeBuffer(&bytes) }
                guard frame.readableBytes == 4 + Int(size) else {
                    input = frame
                    return
                }
                frame.moveReaderIndex(forwardBy: 4)
                let bytes = Data(frame.readBytes(length: Int(size))!)
                input = nil
                frameTimer?.cancel()
                frameTimer = nil
                let decoded = try PeerExchangeCodec.decode(
                    bytes, expectedVersion: PersonalPeerJMAP.wireVersion)
                try receive(decoded)
            }
        } catch { fail(error) }
    }
    private func sendHello(_ binding: PeerExchangeBinding, generation: PersonalPeerProtocol) throws {
        try write(
            .init(
                version: PersonalPeerJMAP.wireVersion, requestID: 0, kind: .declaration,
                body: JSON.encode(PersonalPeerHello(binding, purpose: purpose, generation: generation))))
        helloSent = true
    }
    private var offer: PersonalPeerProtocol {
        offered ?? operations.supportedProtocols(for: purpose)[0]
    }
    private func finishHello() throws {
        guard authenticated, let binding, let remoteHello, !established else { return }
        let permitted = binding.localIsInitiator ? [offer] : operations.supportedProtocols(for: purpose)
        guard
            let generation = try PersonalPeerHello.generation(
                remoteHello, binding: binding, purpose: purpose, permitted: permitted)
        else {
            throw TractandaError("incompatiblePeer", "Personal capability or authenticated identity differs.")
        }
        if binding.localIsInitiator {
            guard helloSent else { return }
            establish(binding, generation: generation)
        } else if readinessTask == nil, !helloSent, let context {
            let operations = operations
            let purpose = purpose
            let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
            let loop = context.eventLoop
            readinessTask = Task {
                let result: Result<Void, Error>
                do {
                    try await operations.protocolAllowed?(binding, generation, purpose)
                    if purpose == .memberControl {
                        try await operations.beforeReady(binding)
                    } else {
                        try await operations.enrollmentValidate!(binding, purpose)
                    }
                    try Task.checkCancellation()
                    result = .success(())
                } catch { result = .failure(error) }
                loop.execute {
                    let owner = bound.value
                    owner.readinessTask = nil
                    guard !owner.failed else { return }
                    do {
                        try result.get()
                        try owner.sendHello(binding, generation: generation)
                        owner.establish(binding, generation: generation)
                    } catch { owner.fail(error) }
                }
            }
        }
    }
    private func establish(_ binding: PeerExchangeBinding, generation: PersonalPeerProtocol) {
        negotiated = generation
        established = true
        handshakeTimer?.cancel()
        handshakeTimer = nil
        ready.succeed(binding)
    }
    private func receive(_ frame: PeerExchangeCodec.Frame) throws {
        if !established {
            guard frame.kind == .declaration, frame.requestID == 0, remoteHello == nil,
                frame.body.count <= 4096
            else {
                throw TractandaError("incompatiblePeer", "Personal capability must precede operations.")
            }
            remoteHello = frame.body
            try finishHello()
            return
        }
        switch frame.kind {
        case .request:
            // Drain only work already accepted before host retirement. Dropped requests
            // cannot extend the drain, acquire authority or preempt a committed reply.
            guard !retiring else { return }
            guard inboundID < UInt64.max, frame.requestID == inboundID + 1, inboundTask == nil, let binding,
                let context, let negotiated
            else {
                throw TractandaError(
                    "invalidPeerFrame", "Personal request is out of order or already active.")
            }
            inboundID = frame.requestID
            let purpose = purpose
            let enrollmentRequest =
                purpose != .memberControl || PersonalEnrollmentJMAP.usesEnrollmentCapability(frame.body)
            let operations = operations
            let permitsMembershipControl = operations.permitsMembershipControl(negotiated)
            let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
            let loop = context.eventLoop
            inboundTimer = timer(context)
            inboundTask = Task {
                let result: Result<PersonalPeerJMAP.Reply, Error>
                do {
                    let response: PersonalPeerJMAP.Reply
                    if enrollmentRequest {
                        guard permitsMembershipControl else {
                            throw TractandaError(
                                "unsupportedPeerOperation", "Enrollment requires a compatible peer.")
                        }
                        // Actual TLS purpose selects the allowlist. JSON can request a surface,
                        // but can never change this host-selected authentication binding.
                        let validator:
                            @Sendable (PeerExchangeBinding, PersonalEnrollmentTransportPurpose) async throws
                                -> Void
                        if let configured = operations.enrollmentValidate {
                            validator = { binding, purpose in
                                try await configured(binding, purpose)
                                try await operations.protocolAllowed?(binding, negotiated, purpose)
                            }
                        } else {
                            validator = { binding, purpose in
                                try await operations.validate(binding)
                                try await operations.protocolAllowed?(binding, negotiated, purpose)
                            }
                        }
                        response = try await PersonalEnrollmentJMAP.execute(
                            frame.body, binding: binding, purpose: purpose,
                            validate: validator,
                            validateProtocol: {
                                try await operations.protocolAllowed?(binding, negotiated, purpose)
                            }, perform: operations.enrollmentHandle)
                    } else {
                        response = try await PersonalPeerJMAP.execute(
                            frame.body, binding: binding,
                            maximumBodyBytes: PeerExchangeCodec.maximumPersonalBodyBytes(),
                            featureControl: negotiated == .rolling,
                            membershipControl: permitsMembershipControl,
                            validate: { binding in
                                try await operations.validate(binding)
                                try await operations.protocolAllowed?(binding, negotiated, purpose)
                            }, perform: operations.handle)
                    }
                    result = .success(response)
                } catch { result = .failure(error) }
                loop.execute {
                    let owner = bound.value
                    owner.inboundTask = nil
                    owner.inboundTimer?.cancel()
                    owner.inboundTimer = nil
                    guard !owner.failed else { return }
                    do {
                        switch result {
                        case .success(let reply):
                            let kind: PeerExchangeCodec.Kind
                            let response: Data
                            switch reply {
                            case .response(let bytes):
                                kind = .response
                                response = bytes
                            case .problem(let bytes):
                                kind = .failure
                                response = bytes
                            }
                            try owner.write(
                                .init(
                                    version: PersonalPeerJMAP.wireVersion, requestID: frame.requestID,
                                    kind: kind, body: response))
                        case .failure(let error):
                            let error = error as? TractandaError
                            try owner.write(
                                .init(
                                    version: PersonalPeerJMAP.wireVersion, requestID: frame.requestID,
                                    kind: .failure,
                                    body: JSON.encode(
                                        PersonalPeerFailure(
                                            code: !enrollmentRequest
                                                ? (error?.code ?? "peerOperationFailed")
                                                : "enrollmentOperationFailed",
                                            message: !enrollmentRequest
                                                ? (error?.message ?? "Personal peer operation failed.")
                                                : "Private enrollment operation failed."))))
                        }
                    } catch { owner.fail(error) }
                }
            }
        case .response, .failure:
            guard let pending, pending.0 == frame.requestID else {
                throw TractandaError("invalidPeerFrame", "Unsolicited personal response.")
            }
            let problem = frame.kind == .failure && PersonalPeerJMAP.isProblem(frame.body)
            let failure =
                frame.kind == .failure && !problem
                ? try JSON.decode(PersonalPeerFailure.self, frame.body) : nil
            self.pending = nil
            outboundTimer?.cancel()
            outboundTimer = nil
            do {
                if let failure {
                    pending.2.fail(TractandaError(failure.code, failure.message))
                } else if problem {
                    pending.2.fail(try PersonalPeerJMAP.problem(frame.body))
                } else {
                    if pending.1.operation.hasPrefix("enrollment.") {
                        pending.2.succeed(try PersonalEnrollmentJMAP.response(frame.body, request: pending.1))
                    } else {
                        pending.2.succeed(try PersonalPeerJMAP.response(frame.body, request: pending.1))
                    }
                }
            } catch { pending.2.fail(error) }
            finishRetirement()
        default: throw TractandaError("invalidPeerFrame", "Repeated personal handshake control.")
        }
    }
    func request(_ request: PeerExchangeRequest) throws -> EventLoopFuture<Data> {
        guard let validator = operations.protocolAllowed, let context, let binding, let negotiated
        else { return try sendRequest(request) }
        let purpose = purpose
        let loop = context.eventLoop
        let bound = NIOLoopBound(self, eventLoop: loop)
        return loop.makeFutureWithTask {
            try await validator(binding, negotiated, purpose)
        }.flatMap {
            do { return try bound.value.sendRequest(request) } catch {
                return loop.makeFailedFuture(error)
            }
        }
    }
    private func sendRequest(_ request: PeerExchangeRequest) throws -> EventLoopFuture<Data> {
        guard established, !failed, !retiring, pending == nil, let context, let binding,
            request.operation.utf8.count <= 128,
            outboundID < UInt64.max, let negotiated
        else {
            throw TractandaError(
                "serviceBusy", "Personal session is unavailable or has an outstanding request.")
        }
        let body: Data
        let permitsMembershipControl = operations.permitsMembershipControl(negotiated)
        if request.operation.hasPrefix("enrollment.") {
            guard permitsMembershipControl else {
                throw TractandaError("unsupportedPeerOperation", "Enrollment requires a compatible peer.")
            }
            body = try PersonalEnrollmentJMAP.request(request, binding: binding, purpose: purpose)
        } else {
            guard purpose == .memberControl else {
                throw TractandaError(
                    "unsupportedPeerOperation", "This private pairing permits only enrollment operations.")
            }
            body = try PersonalPeerJMAP.request(
                request, binding: binding, maximumBodyBytes: PeerExchangeCodec.maximumPersonalBodyBytes(),
                featureControl: negotiated == .rolling, membershipControl: permitsMembershipControl)
        }
        outboundID += 1
        let promise = context.eventLoop.makePromise(of: Data.self)
        pending = (outboundID, request, promise)
        do {
            try write(
                .init(
                    version: PersonalPeerJMAP.wireVersion, requestID: outboundID, kind: .request, body: body))
            outboundTimer = timer(context)
        } catch {
            pending = nil
            promise.fail(error)
            throw error
        }
        return promise.futureResult
    }
    private func timer(_ context: ChannelHandlerContext) -> Scheduled<Void>? {
        guard let seconds = limits.operationSeconds else { return nil }
        let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
        return context.eventLoop.scheduleTask(
            in: .nanoseconds(Int64(seconds * 1_000_000_000))
        ) {
            bound.value.fail(TractandaError("deadlineExceeded", "Personal peer operation expired."))
        }
    }
    private func write(_ frame: PeerExchangeCodec.Frame) throws {
        guard let context, !failed else { throw TractandaError("serviceClosed", "Personal peer is closed.") }
        let buffer = try PeerExchangeCodec.encode(frame, allocator: context.channel.allocator)
        let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
        let reply = frame.kind == .response || frame.kind == .failure
        if reply { replyFlushes += 1 }
        context.writeAndFlush(wrapOutboundOut(buffer)).whenComplete { result in
            let owner = bound.value
            if reply { owner.replyFlushes -= 1 }
            switch result {
            case .failure(let error): owner.fail(error)
            case .success: owner.finishRetirement()
            }
        }
    }
    func retire() {
        retiring = true
        finishRetirement()
    }
    private func finishRetirement() {
        if retiring, inboundTask == nil, pending == nil, replyFlushes == 0 { context?.close(promise: nil) }
    }
    func channelInactive(context: ChannelHandlerContext) {
        if authenticated, helloSent, !established, binding?.localIsInitiator == true, remoteHello == nil {
            fail(PersonalPeerNegotiationError.helloDeclined)
        } else {
            fail(TractandaError("connectionClosed", "Personal peer disconnected."))
        }
        context.fireChannelInactive()
    }
    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        // The TLS link gate also reports an unclean remote close as handshakeRejected.
        // Authentication is already complete here, and no remote declaration was accepted.
        if authenticated, helloSent, !established, binding?.localIsInitiator == true, remoteHello == nil,
            case PeerTLSError.handshakeRejected = error
        {
            fail(PersonalPeerNegotiationError.helloDeclined)
        } else {
            fail(error)
        }
    }
    private func fail(_ error: any Error) {
        guard !failed else { return }
        failed = true
        handshakeTimer?.cancel()
        inboundTimer?.cancel()
        outboundTimer?.cancel()
        frameTimer?.cancel()
        attachTask?.cancel()
        readinessTask?.cancel()
        inboundTask?.cancel()
        if !established { ready.fail(error) }
        pending?.2.fail(error)
        pending = nil
        input = nil
        context?.close(promise: nil)
    }
}
