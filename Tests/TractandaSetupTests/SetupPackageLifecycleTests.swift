import Crypto
import Foundation
import XCTest

@testable import TractandaCore
@testable import TractandaSetup

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

/// Real tiny canonical stores; package payload replacement, privilege and systemd are mocked.
/// These tests do not establish native Linux installation or bundled model inference parity.
final class SetupPackageLifecycleTests: XCTestCase {
    final class Runner: SetupProcessRunning, @unchecked Sendable {
        let definitions: URL
        var running = Set<String>()
        var enabled = Set<String>()
        var calls: [[String]] = []
        var failDisable: String?
        var foreignUnit: String?
        var inventoryResults: [String: ProcessResult] = [:]
        var bootstraps = 0
        var layout17Call: (([String]) throws -> ProcessResult)?
        var stoppedEmbeddingCall: (([String]) throws -> ProcessResult)?
        init(_ definitions: URL) { self.definitions = definitions }
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) throws
            -> ProcessResult
        {
            calls.append([executable] + arguments)
            if executable.hasSuffix("/tractanda-layout17"), let layout17Call {
                return try layout17Call(arguments)
            }
            if let command = arguments.firstIndex(of: "--configure-stopped-bundled-embedding"),
                let stoppedEmbeddingCall
            {
                return try stoppedEmbeddingCall(Array(arguments.dropFirst(command + 1)))
            }
            if let index = arguments.firstIndex(of: "--bootstrap-store") {
                bootstraps += 1
                let identity = try StoreBootstrap.initialize(
                    store: URL(fileURLWithPath: arguments[index + 1]),
                    indexDirectory: URL(fileURLWithPath: arguments[index + 2]),
                    owner: arguments[index + 3], instance: arguments[index + 4],
                    commonStoreID: arguments.count > index + 5 ? arguments[index + 5] : nil)
                return ProcessResult(status: 0, output: identity.map { $0.replicaID + "\n" } ?? "")
            }
            guard executable == "/usr/bin/systemctl", let action = arguments.first else {
                return ProcessResult(status: 0)
            }
            if action == "daemon-reload" { return ProcessResult(status: 0) }
            if action == "list-units" || action == "list-unit-files" {
                if let result = inventoryResults[action] { return result }
                return ProcessResult(status: 0, output: foreignUnit.map { $0 + " loaded\n" } ?? "")
            }
            let unit = arguments.last!
            if action == "show" {
                let unit = arguments[1]
                let definition = definitions.appendingPathComponent(unit)
                let exists = FileManager.default.fileExists(atPath: definition.path)
                return ProcessResult(
                    status: exists ? 0 : 1,
                    output: "LoadState=" + (exists ? "loaded" : "not-found")
                        + "\nActiveState=" + (running.contains(unit) ? "active" : "inactive")
                        + "\nFragmentPath=" + (exists ? definition.path : "")
                        + "\nDropInPaths=\nNeedDaemonReload=no\nMainPID="
                        + (running.contains(unit) ? "4242" : "0")
                        + "\nUnitFileState=" + (enabled.contains(unit) ? "enabled" : "disabled") + "\n")
            }
            if action == "disable", failDisable == unit {
                return ProcessResult(status: 1, output: "fixture stop refusal")
            }
            switch action {
            case "enable": enabled.insert(unit)
            case "start": running.insert(unit)
            case "stop": running.remove(unit)
            case "disable":
                running.remove(unit)
                enabled.remove(unit)
            default: throw SetupError("Unexpected mocked systemctl command.")
            }
            return ProcessResult(status: 0)
        }
    }

    final class Fixture {
        let engine: SetupEngine
        let runner: Runner
        let root: URL
        var failReadiness = false
        var ownerLive = true
        var ownerTicks: UInt64 = 1
        var denyAuthentication = false
        init(root: URL, dataRoot: URL? = nil) throws {
            self.root = root
            let roots = SetupRoots(
                platform: .linux, software: root.appendingPathComponent("p"),
                configuration: root.appendingPathComponent("c"),
                launchDefinitions: root.appendingPathComponent("u"),
                runtime: root.appendingPathComponent("r"),
                data: dataRoot ?? root.appendingPathComponent("d"), indexes: root.appendingPathComponent("i"),
                commands: root.appendingPathComponent("b"))
            runner = Runner(roots.launchDefinitions)
            engine = SetupEngine(
                roots: roots, runner: runner, rootCheck: { true }, trustedOwnership: false,
                peerStatusCall: { _, _ in
                    try .init(state: .disabled, synchronization: .init(state: .disabled))
                }, readinessCheck: { _, _, _ in })
            engine.packageOwnerIdentity = { [unowned self] in
                SetupPackageOwner(
                    pid: getpid(), startTicks: self.ownerTicks, bootID: "00000000-0000-4000-8000-000000000001"
                )
            }
            engine.packageOwnerIsLive = { [unowned self] owner in
                self.ownerLive && owner.startTicks == self.ownerTicks
            }
            engine.packageAuthenticationReadiness = { [unowned self] _ in
                if self.failReadiness { throw SetupError("fixture authentication readiness failure") }
            }
            engine.packageStartPolicy = { [unowned self] unit in
                !(self.denyAuthentication && unit.contains("-authentication-"))
            }
            var files: [BundleManifest.File] = []
            for path in [
                "bin/tractanda", "bin/tractanda-setup", "bin/tractanda-tui", "bin/tractanda-mcp",
                "bin/tractanda-auth-helper", "lib/runtime", "templates/example", "docs/example",
                "licenses/example", "bin/Tractanda_TractandaWeb.resources/Kanban.html",
            ] {
                let url = engine.packagePayload.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let bytes = Data("tiny package fixture".utf8)
                try bytes.write(to: url)
                let mode: UInt16 = path.hasPrefix("bin/tractanda") ? 0o755 : 0o644
                try FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: mode)], ofItemAtPath: url.path)
                files.append(
                    .init(path: path, sha256: Self.digest(bytes), size: UInt64(bytes.count), mode: mode))
            }
            #if arch(arm64)
                let arch = "arm64"
            #else
                let arch = "x86_64"
            #endif
            let manifest = BundleManifest(
                version: "0.1.0-poc.23-package-fixture", platform: "linux", arch: arch,
                files: files, canonicalFormats: .current)
            try JSONEncoder().encode(manifest).write(to: manifestURL)
        }
        static func digest(_ bytes: Data) -> String {
            SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
        var manifestURL: URL { engine.packagePayload.appendingPathComponent("bundle-manifest.json") }
        func options(_ name: String = "a", selection: SetupOptions.StoreSelection = .unconfigured)
            -> SetupOptions
        {
            SetupOptions(
                name: name, owner: NSUserName(), bundle: engine.packagePayload, storeSelection: selection)
        }
        @discardableResult
        func hook(_ action: SetupPackageArguments.Action, _ declaration: SetupPackageCompatibility? = nil)
            throws -> String
        {
            let descriptor = root.appendingPathComponent("descriptor.json")
            if let declaration {
                try engine.writeProtected(declaration.encoded() + Data([10]), to: descriptor, mode: 0o600)
            }
            return try engine.packageLifecycle(
                .init(
                    action: action, descriptor: declaration == nil ? nil : descriptor, instance: nil,
                    candidateBundle: action == .preflight ? engine.packagePayload : nil))
        }
        func configureFresh() throws {
            _ = try hook(.configure, engine.installedPackageCompatibility())
        }
        func install(_ name: String = "a") throws {
            try engine.install(options(name, selection: .standalone))
        }
        /// A data-only package descriptor is available before mocked dpkg overwrites the manifest.
        func next(_ version: String, support: CanonicalFormatSupport? = nil)
            throws -> (SetupPackageCompatibility, Data)
        {
            let old = try JSONDecoder().decode(BundleManifest.self, from: Data(contentsOf: manifestURL))
            let formats = try support ?? XCTUnwrap(old.canonicalFormats)
            let manifest = BundleManifest(
                version: version, platform: old.platform, arch: old.arch,
                files: old.files, canonicalFormats: formats)
            let bytes = try JSONEncoder().encode(manifest)
            return (
                .init(
                    manifestSHA256: Self.digest(bytes), version: version, arch: old.arch,
                    canonicalFormats: try SetupCanonicalPublishing.initialPackageSupport(
                        formats, version: version)), bytes
            )
        }
        func canonicalBytes(_ name: String = "a") throws -> [String: Data] {
            let store = engine.roots.data.appendingPathComponent(name)
            let scan = try XCTUnwrap(
                FileManager.default.enumerator(at: store, includingPropertiesForKeys: [.isRegularFileKey]))
            var files: [String: Data] = [:]
            var total = 0
            while let url = scan.nextObject() as? URL {
                if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    let bytes = try Data(contentsOf: url)
                    total += bytes.count
                    guard total <= 16 * 1024 * 1024 else {
                        throw SetupError("Tiny canonical fixture exceeded its budget.")
                    }
                    files[String(url.path.dropFirst(store.path.count))] = bytes
                }
            }
            return files
        }

        func requireTinyCapacity() throws {
            var info = statvfs()
            guard statvfs(root.path, &info) == 0, info.f_frsize > 0,
                UInt64(info.f_bavail) >= (10 * 1024 * 1024 * 1024 + 16 * 1024 * 1024) / UInt64(info.f_frsize)
            else { throw SetupError("Cannot preserve the tiny enrollment fixture's genuine reserve.") }
            let scan = try XCTUnwrap(
                FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]))
            var count = 0
            var bytes = 0
            while let url = scan.nextObject() as? URL {
                count += 1
                guard count <= 4096 else { throw SetupError("Tiny fixture exceeded its file budget.") }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if values.isRegularFile == true { bytes += values.fileSize ?? 0 }
                guard bytes <= 16 * 1024 * 1024 else {
                    throw SetupError("Tiny fixture exceeded its byte budget.")
                }
            }
        }

        struct Enrollment {
            let source: ItemStore
            let sourceRoot: URL
            let preparation: PeerEnrollment.Preparation
            let request: PeerEnrollmentApproval.Request
        }
        /// Existing real fresh-source / accepted-target APIs, with no fake activation marker.
        func preparedTarget(activate: Bool) throws -> Enrollment {
            try requireTinyCapacity()
            let accounts = SystemAccountDirectory()
            let account = try accounts.user(forUID: getuid())
            let sourceRoot = root.appendingPathComponent("source")
            let target = engine.roots.data.appendingPathComponent("a")
            try FileManager.default.createDirectory(
                at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let source = try ItemStore.initializeFresh(
                root: sourceRoot, accounts: accounts,
                initialAccessConfiguration: .object([
                    "profile": .text(AccessConfiguration.profile), "users": .list([.text(account.name)]),
                    "administration": .text("system"), "administratorGroup": .text(account.primaryGroupName),
                ]))
            let storeID = try CanonicalReaderRequirement.storeIdentity(root: sourceRoot, ownerUID: getuid())
            let sourceID = try XCTUnwrap(source.replicaID)
            let prep = try PeerEnrollment.prepareTarget(
                root: target, commonStoreID: storeID, sourceReplicaID: sourceID)
            let outbound = try PeerPackage.Context(
                peerID: "target", storeID: storeID,
                configurationDigest: Fixture.digest(Data("source generation".utf8)),
                permittedOrigins: [prep.targetReplicaID])
            let inbound = try PeerPackage.Context(
                peerID: "source", storeID: storeID,
                configurationDigest: Fixture.digest(Data("target generation".utf8)),
                permittedOrigins: [sourceID])
            let pairing = try UUID.makeVersion1().uuidString.lowercased()
            let request = try PeerEnrollmentApproval.Request(
                operationID: UUID.makeVersion1().uuidString.lowercased(),
                preparationBytes: JSON.encode(prep), sourceContext: outbound, targetContext: inbound,
                sourceCredential: .init(
                    binding: .init(
                        peerID: outbound.peerID, storeID: storeID,
                        localReplicaID: sourceID, remoteReplicaID: prep.targetReplicaID, pairingID: pairing,
                        localIsInitiator: true, configurationDigest: outbound.configurationDigest),
                    secret: Array(0..<32)),
                targetCredential: .init(
                    binding: .init(
                        peerID: inbound.peerID, storeID: storeID,
                        localReplicaID: prep.targetReplicaID, remoteReplicaID: sourceID, pairingID: pairing,
                        localIsInitiator: false, configurationDigest: inbound.configurationDigest),
                    secret: Array(0..<32)))
            let result = Enrollment(
                source: source, sourceRoot: sourceRoot, preparation: prep, request: request)
            guard activate else { return result }
            let handle = try source.beginPeerEnrollment(request, forUID: getuid())
            var ready = false
            for _ in 0..<256 {
                try requireTinyCapacity()
                if try source.stepPeerEnrollment(
                    handle, forUID: getuid(),
                    window: .init(maximumUnits: 16, maximumEdges: 64)
                ).manifest != nil {
                    ready = true
                    break
                }
            }
            guard ready else { throw SetupError("Tiny source baseline did not close.") }
            let accepted = try source.acceptPeerEnrollment(handle, forUID: getuid())
            let material = try source.peerEnrollmentActivationMaterial(handle, forUID: getuid())
            let bootstrap = try AuthorityRecord.list(
                AuthorityRecordCodec.decode(material.proof.approvalBytes).record.payload["bootstrap"])
            let pin = try PeerEnrollmentActivation.Pin(
                sourceReplicaID: sourceID,
                bootstrap: AuthorityBinding(value: XCTUnwrap(bootstrap.first)),
                approval: XCTUnwrap(accepted.approval))
            let session = try PeerEnrollmentActivation.open(
                root: target, material: material, pin: pin, accounts: accounts)
            defer { session.close() }
            var cursor: PeerPackage.ResumeCursor?
            var work = 0
            repeat {
                try requireTinyCapacity()
                let page = try session.resume(
                    packageID: material.baseline.packageID, cursor: cursor, limit: 4)
                for object in page.objects where !object.verifiedComplete {
                    var offset = object.nextOffset
                    while offset < object.descriptor.length {
                        work += 1
                        guard work <= 4096 else {
                            throw SetupError("Tiny enrollment exceeded its work bound.")
                        }
                        let chunk = try source.readPeerEnrollment(
                            handle, object: object.descriptor, offset: offset, forUID: getuid())
                        _ = try session.append(
                            packageID: material.baseline.packageID, object: object.descriptor,
                            offset: offset, bytes: chunk.bytes)
                        offset += chunk.bytes.count
                    }
                }
                if !page.blockedOnIndex { cursor = page.nextCursor }
                if !page.blockedOnIndex && cursor == nil { break }
            } while work <= 4096
            _ = try session.finish()
            try source.registerAcceptedPeerEnrollment(handle, forUID: getuid())
            return result
        }

        func verifyAdoptionAsFixtureCustodian() {
            engine.packagePreparedVerification = { receipt, storeID, replicaID in
                try ItemStore.verifyPersonalSyncReplicaForSetup(
                    root: URL(fileURLWithPath: receipt.store),
                    indexDirectory: URL(fileURLWithPath: receipt.indexDirectory),
                    expectedStoreID: storeID, expectedReplicaID: replicaID)
            }
        }

        func personalReplica() throws -> (PersonalSyncIdentity, Revision, PeerCredential) {
            try requireTinyCapacity()
            let account = try SystemAccountDirectory().user(forUID: getuid())
            let target = engine.roots.data.appendingPathComponent("a")
            let store = try ItemStore.createPersonalSyncReplica(
                root: target, storeID: UUID.makeVersion1().uuidString.lowercased(),
                accessConfiguration: .object([
                    "profile": .text(AccessConfiguration.profile), "users": .list([.text(account.name)]),
                    "administration": .text("system"), "administratorGroup": .text(account.primaryGroupName),
                ]))
            let identity = try store.personalSyncIdentity()
            let item = try store.withAccess(forUID: getuid()) {
                try store.commit(
                    .init(
                        classID: "Item",
                        changes: [
                            "subject": .text("preserved personal replica"),
                            "permissions": .object([
                                "profile": .text(ItemPermissions.profile), "owner": .text(account.name),
                                "group": .text(account.primaryGroupName), "mode": .integer(0o640),
                                "acl": .object([:]),
                            ]),
                        ], operationID: "personal-adoption-content"))
            }.revision
            let remote = try UUID.makeVersion1().uuidString.lowercased()
            let config = try PersonalMembershipConfiguration(
                storeID: identity.storeID, configurationID: UUID.makeVersion1().uuidString.lowercased(),
                members: [
                    .init(replicaID: identity.replicaID, hostname: "target.fixture"),
                    .init(replicaID: remote, hostname: "source.fixture"),
                ])
            _ = try store.preparePersonalMembershipChange(configuration: config, expectedDigest: nil)
            let credential = try PeerCredential(
                binding: .init(
                    peerID: "source", storeID: identity.storeID,
                    localReplicaID: identity.replicaID, remoteReplicaID: remote,
                    pairingID: UUID.makeVersion1().uuidString.lowercased(), localIsInitiator: true,
                    configurationDigest: config.digest), secret: Array(repeating: 0x61, count: 32))
            try store.registerPersonalPeerCredentials([credential], configuration: config)
            return (identity, item, credential)
        }

        /// Real canonical retirement/control intake; no forged disposed flag or replacement ID.
        func disposePreparedTarget(_ enrollment: Enrollment) throws {
            let prep = enrollment.preparation
            let targetRoot = engine.roots.data.appendingPathComponent("a")
            try enrollment.source.withAccess(forUID: getuid()) {
                try enrollment.source.removePeerIntake(
                    peerID: enrollment.request.sourceContext.peerID,
                    retiredOriginIDs: [prep.targetReplicaID],
                    operationID: UUID.makeVersion1().uuidString.lowercased())
            }
            let target = try ItemStore.openInitialized(root: targetRoot)
            var objects: [(PeerPackage.Object, Data)] = []
            let files = try XCTUnwrap(
                FileManager.default.enumerator(at: enrollment.sourceRoot, includingPropertiesForKeys: nil))
            for case let file as URL in files {
                let authority = file.pathExtension == "authority"
                guard authority || file.pathExtension == "tractanda" && file.path.contains("/items/") else {
                    continue
                }
                try requireTinyCapacity()
                let bytes = try Data(contentsOf: file)
                let id =
                    authority
                    ? try AuthorityRecordCodec.decode(bytes).record.recordID
                    : try RecordCodec.decode(bytes).revisionID
                objects.append(
                    (
                        .init(
                            kind: authority ? .authority : .item, id: id, length: bytes.count,
                            sha256: Fixture.digest(bytes)), bytes
                    ))
            }
            let page = try JSON.encode(PeerPackage.Page(objects: objects.map(\.0), children: []))
            let index = PeerPackage.Object(
                kind: .index, id: try UUID.makeVersion1().uuidString.lowercased(),
                length: page.count, sha256: Fixture.digest(page))
            let manifest = PeerPackage.Manifest(
                packageID: try UUID.makeVersion1().uuidString.lowercased(),
                storeID: prep.commonStoreID, root: index)
            let context = enrollment.request.targetContext
            _ = try target.beginPeerIntake(context: context, manifestBytes: JSON.encode(manifest))
            for (object, bytes) in [(index, page)] + objects {
                for offset in stride(from: 0, to: bytes.count, by: object.chunkBytes) {
                    _ = try target.appendPeerObject(
                        context: context, packageID: manifest.packageID, object: object,
                        offset: offset,
                        bytes: Data(bytes[offset..<min(bytes.count, offset + object.chunkBytes)]))
                }
            }
            _ = try target.commitPeerIntake(
                context: context, packageID: manifest.packageID,
                expectedContextToken: target.peerIntakeContextToken())
            XCTAssertThrowsError(try target.peerRuntimeMaterial()) {
                XCTAssertEqual(($0 as? TractandaError)?.code, "localReplicaRetired")
            }
        }
    }

    private var root: URL?
    private func fixture() throws -> Fixture {
        let root = try GuardedFixtureDirectory.create(
            prefix: "pkg", source: "SetupPackageLifecycleTests", test: name)
        self.root = root
        // Foundation canonicalizes /private/tmp to /tmp on macOS; keep mock package
        // root and standardized bundle spelling identical without relaxing the product guard.
        return try Fixture(root: root.standardizedFileURL)
    }
    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    func testFreshPackageAcceptsExactEmptyUnitFileInventoryExitOne() throws {
        let f = try fixture()
        f.runner.inventoryResults["list-unit-files"] = ProcessResult(status: 1)
        try f.configureFresh()
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
        XCTAssertEqual(try f.engine.readPackageState()?.instances, [])
        XCTAssertEqual(f.runner.bootstraps, 0)
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertFalse(f.engine.exists(f.engine.roots.data))
    }

    func testFailedOrNonemptyInventoryCannotClaimNoManagedServices() throws {
        let f = try fixture()
        for (action, result) in [
            (
                "list-unit-files",
                ProcessResult(status: 1, output: "tractanda-server-foreign.service disabled\n")
            ),
            ("list-unit-files", ProcessResult(status: 1, output: "Failed to connect to bus")),
            ("list-unit-files", ProcessResult(status: 1, output: "\n")),
            ("list-unit-files", ProcessResult(status: 2)),
            ("list-units", ProcessResult(status: 1)),
        ] {
            f.runner.inventoryResults = [action: result]
            XCTAssertThrowsError(try f.engine.verifyPackageDefinitionFiles([]))
        }
        XCTAssertEqual(f.runner.bootstraps, 0)
        XCTAssertTrue(f.runner.running.isEmpty)
    }

    func testFreshPackageConfigureNeverSelectsInitializesOrStartsAStore() throws {
        let f = try fixture()
        try f.configureFresh()
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
        XCTAssertEqual(try f.engine.readPackageState()?.instances, [])
        XCTAssertEqual(f.runner.bootstraps, 0)
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertFalse(f.engine.exists(f.engine.roots.data))
        XCTAssertThrowsError(try f.engine.install(f.options()))
        try f.install()
        XCTAssertEqual(f.runner.bootstraps, 1)
        XCTAssertEqual(try f.engine.readReceipt("a")?.state, .active)
    }

    func testFreshPersonalTargetKeepsDpkgBinaryAndPinsGeneratedIdentity() throws {
        let f = try fixture()
        try f.configureFresh()
        let storeID = try UUID.makeVersion1().uuidString.lowercased()
        let options = f.options(selection: .freshPersonalTarget(storeID: storeID))
        let state = try XCTUnwrap(f.engine.readPackageState())
        XCTAssertEqual(state.phase, .committed)
        XCTAssertEqual(
            state.incoming?.manifestSHA256, try f.engine.installedPackageCompatibility().manifestSHA256)
        XCTAssertEqual(options.bundle.standardizedFileURL.path, f.engine.packagePayload.path)
        try f.engine.install(options)
        let receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        XCTAssertEqual(receipt.freshTargetStoreID, storeID)
        XCTAssertNotNil(receipt.freshTargetReplicaID)
        XCTAssertEqual(receipt.release, f.engine.packagePayload.path)
        XCTAssertTrue(receipt.initialized)
        XCTAssertThrowsError(try f.engine.install(f.options(selection: .standalone)))
        XCTAssertEqual(try f.engine.readReceipt("a")?.freshTargetReplicaID, receipt.freshTargetReplicaID)
    }

    func testUnconfiguredInstalledPackagePreflightAndUpgradeRequireNoInstance() throws {
        let f = try fixture()
        try f.configureFresh()
        let beforeAbort = try f.engine.readPackageState()
        XCTAssertTrue(try f.hook(.abortUpgrade).contains("No service action"))
        XCTAssertEqual(try f.engine.readPackageState(), beforeAbort)
        XCTAssertNil(try f.engine.readReceipt("a"))
        let original = try f.engine.installedPackageCompatibility()
        XCTAssertEqual(try f.engine.compatibilityOfInstalledUpgradeSource(), original)
        XCTAssertNoThrow(try f.hook(.preflight, original))
        let (incoming, bytes) = try f.next("0.1.0-poc.16.2")
        _ = try f.hook(.preinst, incoming)
        try bytes.write(to: f.manifestURL)  // actual simulated dpkg unpack
        XCTAssertTrue(try f.hook(.configure, incoming).contains("0 verified restart"))
        XCTAssertNil(try f.engine.readReceipt("a"))
        XCTAssertEqual(try f.engine.readPackageState()?.incoming, incoming)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
    }

    func testPoc24ToPoc25PackageHooksPreserveEmptyAndConfiguredStoreIntent() throws {
        let current = SetupPackageCompatibilityTests.poc25Support
        let contextual = CanonicalFormatSupport.contextualPages
        let fence = CanonicalFormatSupport.contextualPagesReaderFence
        let priorSupport = CanonicalFormatSupport(
            readerLevel: current.readerLevel, writerLevel: current.writerLevel, read: current.read,
            write: current.write,
            capabilities: current.capabilities.filter { $0 != contextual && $0 != fence },
            writeCapabilities: current.writeCapabilities.filter { $0 != contextual })
        for configured in [false, true] {
            let f = try fixture()
            let (prior, priorBytes) = try f.next("0.1.0-poc.24", support: priorSupport)
            try priorBytes.write(to: f.manifestURL)
            try f.configureFresh()
            XCTAssertEqual(try f.engine.readPackageState()?.incoming, prior)
            if configured {
                try f.install()
                let receipt = try XCTUnwrap(f.engine.readReceipt("a"))
                let root = URL(fileURLWithPath: receipt.store)
                try CanonicalReaderRequirement.withWriterLock(root: root, ownerUID: getuid()) {
                    try CanonicalReaderRequirement.beforeDocumentPlacementPublication(
                        root: root, ownerUID: getuid(),
                        requiredFeatures: [CanonicalFormatSupport.extendedDocTags],
                        support: priorSupport)
                }
            }
            let before = try configured ? f.canonicalBytes() : [:]
            _ = try f.hook(.prermUpgrade)
            let (incoming, bytes) = try f.next("0.1.0-poc.25", support: current)
            XCTAssertTrue(incoming.canonicalFormats.capabilities.contains(contextual))
            XCTAssertFalse(incoming.canonicalFormats.writeCapabilities.contains(contextual))
            _ = try f.hook(.preinst, incoming)
            XCTAssertEqual(try f.engine.readPackageState()?.phase, .awaitingUnpack)
            try bytes.write(to: f.manifestURL)
            let result = try f.hook(.configure, incoming)
            XCTAssertTrue(result.contains(configured ? "1 verified restart" : "0 verified restart"))
            XCTAssertEqual(try f.engine.readPackageState()?.incoming, incoming)
            XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
            if configured {
                XCTAssertEqual(try f.canonicalBytes(), before)
            } else {
                XCTAssertNil(try f.engine.readReceipt("a"))
                XCTAssertTrue(f.runner.running.isEmpty)
            }
        }
    }

    func testFreshPoc25PackageLeavesContextualSupportAvailableBeforeInstanceSetup() throws {
        let f = try fixture()
        let (incoming, bytes) = try f.next("0.1.0-poc.25")
        try bytes.write(to: f.manifestURL)
        try f.configureFresh()
        XCTAssertEqual(try f.engine.readPackageState()?.incoming, incoming)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
        XCTAssertFalse(f.engine.exists(f.engine.roots.data))
        XCTAssertTrue(f.runner.running.isEmpty)
    }

    func testConfigureConsumesBoundEmptyPoc20UpgradeOnlyWithNoInstances() throws {
        let f = try fixture()
        let (old, oldBytes) = try f.next("0.1.0-poc.20")
        try oldBytes.write(to: f.manifestURL)
        try f.configureFresh()
        let before = try f.engine.readPackageState()
        XCTAssertTrue(try f.hook(.abortUpgrade).contains("No service action"))
        XCTAssertEqual(try f.engine.readPackageState(), before)

        _ = try f.hook(.prermUpgrade)
        var prepared = try XCTUnwrap(f.engine.readPackageState())
        XCTAssertEqual(prepared.original, old)
        let (incoming, bytes) = try f.next("0.1.0-poc.24")
        let commitment =
            SetupPackageCompatibility.emptySourcePreUnpack + Fixture.digest(try incoming.encoded())
        prepared.recoveryReason =
            SetupPackageCompatibility.emptySourcePreUnpack + String(repeating: "0", count: 64)
        try f.engine.writePackageState(prepared)
        try bytes.write(to: f.manifestURL)
        XCTAssertThrowsError(try f.hook(.configure, incoming))
        XCTAssertEqual(try f.engine.readPackageState(), prepared)

        prepared.recoveryReason = commitment
        try f.engine.writePackageState(prepared)
        for directory in [f.engine.roots.data, f.engine.roots.indexes] {
            try f.engine.ensureRootDirectory(directory)
            let retained = directory.appendingPathComponent("retained-test-file")
            let contents = Data("Keep this even without a receipt".utf8)
            try contents.write(to: retained)
            XCTAssertThrowsError(try f.hook(.configure, incoming))
            XCTAssertEqual(try Data(contentsOf: retained), contents)
            XCTAssertEqual(try f.engine.readPackageState(), prepared)
            try FileManager.default.removeItem(at: retained)
        }
        f.runner.foreignUnit = "tractanda-server-unregistered.service"
        XCTAssertThrowsError(try f.hook(.configure, incoming))
        XCTAssertEqual(try f.engine.readPackageState(), prepared)
        f.runner.foreignUnit = nil
        // A previous package delivery can already be unpacked when the repair preinst runs.
        prepared.incoming = incoming
        prepared.observed = incoming
        try f.engine.writePackageState(prepared)
        XCTAssertTrue(try f.hook(.configure, incoming).contains("no instance"))
        let committed = try XCTUnwrap(f.engine.readPackageState())
        XCTAssertEqual(committed.operationID, prepared.operationID)
        XCTAssertEqual(committed.phase, .committed)
        XCTAssertEqual(committed.incoming, incoming)
        XCTAssertEqual(committed.observed, incoming)
        XCTAssertNil(committed.recoveryReason)
        XCTAssertTrue(try f.hook(.configure, incoming).contains("already committed"))
        XCTAssertEqual(f.runner.bootstraps, 0)
        XCTAssertTrue(try f.engine.installationReceipts().isEmpty)
        XCTAssertFalse(
            f.runner.calls.contains { $0.first == "/usr/bin/systemctl" && $0.dropFirst().first == "start" })
    }

    private func selectedGranite() -> EmbeddingPayload {
        let code = DocumentConverterIdentity.currentRuntimeCodeSHA256
        let previous = EmbeddingPayload.granite
        var candidate = EmbeddingPayload(
            backend: previous.backend, modelDirectory: previous.modelDirectory, model: previous.model,
            modelRevision: previous.modelRevision.components(separatedBy: ":vmlx-")[0] + ":runtime-code-"
                + code, dimensions: previous.dimensions)
        candidate.runtimeSource = .init(
            schema: "tractanda.runtime-source-payload.v1",
            vmlxRevision: "698e6ce2511d227eae9a53b7ed6a032fbf1e65b2",
            mlxRevision: "6b113d2fc115fabb3ea033191c79398b934395c2",
            runtimeCodeSHA256: code,
            executionSHA256: "fdf7855b2feb424ef4ebafe9ff298fd680af936bdb0d90a92d9ffd5a50154ee2",
            sourceReceiptSHA256: String(repeating: "a", count: 64),
            sourceManifestPath: "licenses/RuntimeSources/embeddings.json",
            sourceManifestSHA256: String(repeating: "b", count: 64),
            qualificationSHA256: "e382c7796bf181edfd8de29f5aff187f6ccf060d333018714019dff756e980e4")
        return candidate
    }

    func testRollingPackageAdmitsQualifiedRuntimeWithoutTreatingItAsSameEmbeddingFingerprint() throws {
        let candidate = selectedGranite()
        let old = SetupPackageCompatibility(
            manifestSHA256: String(repeating: "0", count: 64), version: "0.1.0-poc.20", arch: "x86_64",
            canonicalFormats: .current, embedding: .granite)
        let incoming = SetupPackageCompatibility(
            manifestSHA256: String(repeating: "1", count: 64), version: "0.1.0-poc.21", arch: "x86_64",
            canonicalFormats: .current, embedding: candidate)
        XCTAssertFalse(EmbeddingPayload.sameModelRecipe(candidate, .granite))
        XCTAssertNoThrow(try incoming.requireRollingUpgrade(from: old))
        XCTAssertFalse(incoming.permitsBundledEmbeddingUpgrade(from: .legacyQwen))
        let wrongArchitecture = SetupPackageCompatibility(
            manifestSHA256: incoming.manifestSHA256, version: incoming.version, arch: "arm64",
            canonicalFormats: .current, embedding: candidate)
        XCTAssertFalse(wrongArchitecture.permitsBundledEmbeddingUpgrade(from: .granite))
    }

    func testStoppedSemanticRuntimeCASReplaysAfterUncertainWriteAndPreservesConfiguration() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        try f.engine.stop(f.options())
        var receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        receipt.embedding = .granite
        receipt.embeddingConfigured = true
        let configPath = URL(fileURLWithPath: receipt.store).appendingPathComponent("semantic.json")
        var original = f.engine.graniteConfiguration(for: receipt, payload: .granite)
        original.providerTimeoutSeconds = 45
        var foreign = original
        foreign.endpoint = "http://127.0.0.1:8090/v1/embeddings"
        try JSONEncoder().encode(foreign).write(to: configPath)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configPath.path)
        XCTAssertThrowsError(try f.engine.prepareBundledEmbeddingUpgrade(&receipt))
        try JSONEncoder().encode(original).write(to: configPath)
        try f.engine.prepareBundledEmbeddingUpgrade(&receipt)
        XCTAssertNotEqual(receipt.embeddingConfigurationID, original.configurationID)
        receipt.embedding = selectedGranite()
        try f.engine.writeReceipt(receipt)
        let intendedID = receipt.embeddingConfigurationID
        let running = f.runner.running
        f.runner.calls.removeAll()
        var accepted = 0
        f.runner.stoppedEmbeddingCall = { args in
            let expected = try XCTUnwrap(Data(base64Encoded: args[1]))
            let target = try XCTUnwrap(Data(base64Encoded: args[2]))
            let persisted = try XCTUnwrap(f.engine.readReceipt("a"))
            XCTAssertEqual(persisted.embeddingConfigurationID, intendedID)
            XCTAssertEqual(persisted.embeddingPreviousConfiguration, original)
            XCTAssertFalse(persisted.embeddingConfigured)
            try StoppedBundledEmbeddingUpgrade.apply(
                root: URL(fileURLWithPath: args[0]), ownerUID: getuid(),
                expected: expected, candidate: target)
            accepted += 1
            return ProcessResult(status: accepted == 1 ? 1 : 0)
        }
        XCTAssertThrowsError(try f.engine.configureStoppedBundledEmbedding(&receipt))
        receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        XCTAssertEqual(receipt.embeddingConfigurationID, intendedID)
        try f.engine.configureStoppedBundledEmbedding(&receipt)
        XCTAssertNil(receipt.embeddingPreviousConfiguration)
        XCTAssertTrue(receipt.embeddingConfigured)
        let effective = try XCTUnwrap(f.engine.semanticConfigurationSnapshot(receipt))
        XCTAssertEqual(effective.configurationID, intendedID)
        XCTAssertEqual(effective.providerTimeoutSeconds, original.providerTimeoutSeconds)
        XCTAssertEqual(effective.endpoint, original.endpoint)
        XCTAssertEqual(effective.modelRevision, selectedGranite().modelRevision)
        XCTAssertEqual(accepted, 2)
        XCTAssertEqual(f.runner.running, running)
        XCTAssertFalse(f.runner.calls.contains(where: { $0.contains("start") }))
    }

    func testHistoricalInstalledVerificationRequiresReceiptAndExactInventory() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let manifest = try f.engine.verifyHistoricalInstalledBundle()
        XCTAssertEqual(manifest.version, (try f.engine.installedPackageCompatibility()).version)
        let file = f.engine.packagePayload.appendingPathComponent("bin/tractanda")
        let original = try Data(contentsOf: file)
        try Data("tampered".utf8).write(to: file)
        XCTAssertThrowsError(try f.engine.verifyHistoricalInstalledBundle())
        try original.write(to: file)
        XCTAssertNoThrow(try f.engine.verifyHistoricalInstalledBundle())
        var receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        receipt.manifestSHA256 = String(repeating: "b", count: 64)
        try f.engine.writeReceipt(receipt)
        XCTAssertThrowsError(try f.engine.verifyHistoricalInstalledBundle())
    }

    func testHistoricalSameConverterDifferentRuntimeIsReceiptAnchoredData() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let prior = try JSONDecoder().decode(BundleManifest.self, from: Data(contentsOf: f.manifestURL))
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(DocumentExtractionPayload.pinned)) as? [String: Any])
        var identity = try XCTUnwrap(object["identity"] as? [String: Any])
        identity["converter"] = try XCTUnwrap(
            DocumentConverterIdentity.approvedLinuxConverter(architecture: prior.arch))
        identity["runtimeRevision"] = String(repeating: "a", count: 40)
        object["identity"] = identity
        let document = try JSONDecoder().decode(
            DocumentExtractionPayload.self,
            from: JSONSerialization.data(withJSONObject: object))
        var files = prior.files
        let paths = Set(
            [
                document.converterPath, document.modelManifestPath,
                document.runtimePatchManifestPath, document.runtimePatchPath,
            ].compactMap { $0 } + document.noticePaths)
        for path in paths {
            let url = f.engine.packagePayload.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data(("historical-" + path).utf8)
            try data.write(to: url)
            let mode: UInt16 = path == document.converterPath ? 0o755 : 0o644
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: mode)], ofItemAtPath: url.path)
            files.append(
                .init(path: path, sha256: Fixture.digest(data), size: UInt64(data.count), mode: mode))
        }
        let historical = BundleManifest(
            version: prior.version, platform: prior.platform, arch: prior.arch,
            files: files, documentExtraction: document, canonicalFormats: prior.canonicalFormats)
        let bytes = try JSONEncoder().encode(historical)
        try bytes.write(to: f.manifestURL)
        let descriptor = SetupPackageCompatibility(
            manifestSHA256: Fixture.digest(bytes),
            version: prior.version, arch: prior.arch,
            canonicalFormats: try SetupCanonicalPublishing.initialPackageSupport(
                XCTUnwrap(prior.canonicalFormats), version: prior.version),
            documentExtraction: document)
        var state = try SetupPackageState(original: descriptor, instances: [])
        state.incoming = descriptor
        state.observed = descriptor
        state.phase = .committed
        try f.engine.writePackageState(state)
        var receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        receipt.manifestSHA256 = descriptor.manifestSHA256
        receipt.documentExtraction = document
        try f.engine.writeReceipt(receipt)
        XCTAssertThrowsError(try f.engine.verifyBundle(at: f.engine.packagePayload))
        XCTAssertEqual(receipt.documentExtraction?.workerPoolProtocol, "tractanda.native-document-pool.v1")
        XCTAssertNil(descriptor.documentExtraction?.workerPoolProtocol)
        XCTAssertEqual(try f.engine.compatibilityOfInstalledUpgradeSource(), descriptor)
        // An upgrade/reinstall and its failed or abort recovery retain a projected v1
        // transaction alongside the full receipt. The protected actual bundle stays bound.
        state.instances = [
            .init(
                name: "a", originalManifestSHA256: descriptor.manifestSHA256,
                wasRunning: true, wasEnabled: true, embeddingWasRunning: false,
                authenticationWasRunning: false)
        ]
        for phase in [SetupPackageState.Phase.awaitingUnpack, .failed] {
            state.phase = phase
            try f.engine.writePackageState(state)
            XCTAssertEqual(try f.engine.compatibilityOfInstalledUpgradeSource(), descriptor)
        }
        state.phase = .committed
        try f.engine.writePackageState(state)
        // The projection must never mask a full receipt that differs from these exact bytes.
        var tampered = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as? [String: Any])
        tampered.removeValue(forKey: "workerPoolProtocol")
        receipt.documentExtraction = try JSONDecoder().decode(
            DocumentExtractionPayload.self, from: JSONSerialization.data(withJSONObject: tampered))
        try f.engine.writeReceipt(receipt)
        XCTAssertThrowsError(try f.engine.compatibilityOfInstalledUpgradeSource())
        receipt.documentExtraction = document
        try f.engine.writeReceipt(receipt)
        receipt.manifestSHA256 = String(repeating: "b", count: 64)
        try f.engine.writeReceipt(receipt)
        XCTAssertThrowsError(try f.engine.compatibilityOfInstalledUpgradeSource())
    }

    func testUnsupportedDescriptorPreflightLeavesRunningServicesAndJournalUntouched() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let original = try f.engine.installedPackageCompatibility()
        let incompatible = SetupPackageCompatibility(
            manifestSHA256: String(repeating: "b", count: 64), version: "1.0.0",
            arch: original.arch, canonicalFormats: .legacy)
        let before = try XCTUnwrap(f.engine.readPackageState())
        let running = f.runner.running
        let enabled = f.runner.enabled
        let calls = f.runner.calls.count
        XCTAssertNoThrow(try f.hook(.preflight, original))
        let binary = f.engine.packagePayload.appendingPathComponent("bin/tractanda")
        let actualBytes = try Data(contentsOf: binary)
        try Data("tampered executable".utf8).write(to: binary)
        XCTAssertThrowsError(try f.hook(.preflight, original))
        try actualBytes.write(to: binary)
        XCTAssertThrowsError(try f.hook(.preflight, incompatible))
        XCTAssertThrowsError(try f.hook(.preinst, incompatible))
        let unknownSemantic = SetupPackageCompatibility(
            manifestSHA256: String(repeating: "c", count: 64), version: "1.0.0", arch: original.arch,
            canonicalFormats: original.canonicalFormats, semanticProfile: "tractanda.peer-exchange.v99")
        XCTAssertThrowsError(try f.hook(.preinst, unknownSemantic))
        XCTAssertEqual(try f.engine.readPackageState(), before)
        XCTAssertEqual(f.runner.running, running)
        XCTAssertEqual(f.runner.enabled, enabled)
        XCTAssertEqual(f.runner.calls.count, calls)
        try f.engine.packageRuntimeGuard("a")
    }

    func testLegacyStopOnlyThenNewConfigureUsesActualIncomingPayload() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let (incoming, bytes) = try f.next("0.1.0-poc.16.2")
        _ = try f.hook(.prermUpgrade)  // actual old prerm stop-only contract
        var retained = try XCTUnwrap(f.engine.readPackageState())
        let (rejectedEarlier, _) = try f.next("0.1.0-poc.16.1")
        retained.phase = .failed
        retained.incoming = rejectedEarlier  // historical failed attempt, not the new package
        try f.engine.writePackageState(retained)
        _ = try f.hook(.prermUpgrade)  // old stop-only recovery keeps original intent
        _ = try f.hook(.prermUpgrade)  // new preinst calls old helper without fabricated descriptor
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .quiesced)
        XCTAssertEqual(try f.engine.readPackageState()?.incoming, rejectedEarlier)
        try bytes.write(to: f.manifestURL)  // dpkg unpacks its actual new package
        XCTAssertTrue(try f.hook(.configure, incoming).contains("1 verified restart"))
        XCTAssertEqual(try f.engine.readPackageState()?.incoming, incoming)
        try f.engine.packageRuntimeGuard("a")
    }

    func testOldPrermAndRepeatedPreinstRetainOriginalRunningIntentAndBlockStarts() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let (incoming, _) = try f.next("0.1.0-poc.16")
        _ = try f.hook(.prermUpgrade)
        _ = try f.hook(.prermUpgrade)
        _ = try f.hook(.preinst, incoming)
        _ = try f.hook(.preinst, incoming)
        let state = try XCTUnwrap(f.engine.readPackageState())
        XCTAssertEqual(state.phase, .awaitingUnpack)
        XCTAssertTrue(try XCTUnwrap(state.instances.first).wasRunning)
        XCTAssertTrue(try XCTUnwrap(state.instances.first).wasEnabled)
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertTrue(f.runner.enabled.isEmpty)
        XCTAssertThrowsError(try f.engine.packageRuntimeGuard("a"))
        XCTAssertThrowsError(try f.engine.start(f.options()))
        XCTAssertThrowsError(try f.engine.install(f.options(), upgrade: true))
    }

    func testCompatibleConfigureRestartsAutomaticallyAndRetryDoesNotRecaptureIntent() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let before = try f.canonicalBytes()
        let (incoming, bytes) = try f.next("0.1.0-poc.16")
        _ = try f.hook(.prermUpgrade)
        _ = try f.hook(.preinst, incoming)
        try bytes.write(to: f.manifestURL)  // Mock dpkg unpack, never a Setup payload copy.
        XCTAssertTrue(try f.hook(.configure, incoming).contains("1 verified restart"))
        try f.engine.packageRuntimeGuard("a")
        let starts = f.runner.calls.filter { $0.dropFirst().first == "start" }.count
        _ = try f.hook(.configure, incoming)
        XCTAssertEqual(f.runner.calls.filter { $0.dropFirst().first == "start" }.count, starts)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
        XCTAssertEqual(try f.engine.readReceipt("a")?.manifestSHA256, incoming.manifestSHA256)
        XCTAssertEqual(try f.canonicalBytes(), before)
        XCTAssertEqual(f.runner.bootstraps, 1)
    }

    func testPartialAllInstanceStopFailureRetainsPendingStateAndOriginalPayload() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install("a")
        try f.install("b")
        let digest = try f.engine.sha256(f.manifestURL)
        f.runner.failDisable = f.engine.serviceBackend.name("b")
        XCTAssertThrowsError(try f.hook(.prermUpgrade))
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .failed)
        XCTAssertEqual(try f.engine.readPackageState()?.instances.count, 2)
        XCTAssertFalse(f.runner.running.contains(f.engine.serviceBackend.name("a")))
        XCTAssertTrue(f.runner.running.contains(f.engine.serviceBackend.name("b")))
        XCTAssertEqual(try f.engine.sha256(f.manifestURL), digest)
        XCTAssertThrowsError(try f.engine.packageRuntimeGuard("b"))
        f.runner.failDisable = nil
        _ = try f.hook(.prermUpgrade)
        XCTAssertTrue(f.runner.running.isEmpty)
    }

    func testFailedConfigureKeepsActualProgramAndOlderDebReinstallUsesOriginalIntent() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let originalBytes = try Data(contentsOf: f.manifestURL)
        let original = try f.engine.installedPackageCompatibility()
        let before = try f.canonicalBytes()
        let (incoming, bytes) = try f.next("0.1.0-poc.16")
        _ = try f.hook(.prermUpgrade)
        _ = try f.hook(.preinst, incoming)
        try bytes.write(to: f.manifestURL)
        f.failReadiness = true
        XCTAssertThrowsError(try f.hook(.configure, incoming))
        XCTAssertEqual(try Data(contentsOf: f.manifestURL), bytes)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .failed)
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertTrue(f.runner.enabled.isEmpty)
        XCTAssertThrowsError(try f.engine.packageRuntimeGuard("a"))
        _ = try f.hook(.preinst, original)
        try originalBytes.write(to: f.manifestURL)
        // A failed configure can retain a receipt for observed incoming bytes;
        // the transaction binds both it and the actual restored original.
        XCTAssertNoThrow(try f.engine.verifyHistoricalInstalledBundle())
        let savedReceipt = try XCTUnwrap(f.engine.readReceipt("a"))
        var unrelatedReceipt = savedReceipt
        unrelatedReceipt.manifestSHA256 = String(repeating: "f", count: 64)
        try f.engine.writeReceipt(unrelatedReceipt)
        XCTAssertThrowsError(try f.engine.verifyHistoricalInstalledBundle())
        try f.engine.writeReceipt(savedReceipt)
        f.failReadiness = false
        _ = try f.hook(.configure, original)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
        XCTAssertTrue(f.runner.running.contains(f.engine.serviceBackend.name("a")))
        XCTAssertEqual(try f.canonicalBytes(), before)
        XCTAssertEqual(f.runner.bootstraps, 1)
    }

    func testRejectedIncomingRetainsObservedFailedPayloadForSubsequentRecovery() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let original = try f.engine.installedPackageCompatibility()
        let (incoming, bytes) = try f.next("0.1.0-poc.16")
        _ = try f.hook(.preinst, incoming)
        try bytes.write(to: f.manifestURL)
        f.failReadiness = true
        XCTAssertThrowsError(try f.hook(.configure, incoming))
        let rejected = SetupPackageCompatibility(
            manifestSHA256: String(repeating: "b", count: 64),
            version: "1.0.0", arch: incoming.arch, canonicalFormats: .legacy)
        XCTAssertThrowsError(try f.hook(.preinst, rejected))
        let state = try XCTUnwrap(f.engine.readPackageState())
        XCTAssertEqual(state.observed?.manifestSHA256, incoming.manifestSHA256)
        XCTAssertEqual(state.incoming, incoming)  // Rejected preflight did not mutate retained intent.
        XCTAssertEqual(try f.engine.sha256(f.manifestURL), incoming.manifestSHA256)
        _ = try f.hook(.preinst, original)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .awaitingUnpack)
    }

    func testDeadConfigureOwnerDeniesLaterStartAndRetryRetainsCapturedIntent() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let incoming = try f.engine.installedPackageCompatibility()
        var state = try f.engine.preparePackageUpgrade(incoming: incoming)
        state.phase = .configuring
        state.owner = try f.engine.packageOwnerIdentity()
        state.startupPermitted = ["a"]
        try f.engine.writePackageState(state)
        try f.engine.packageRuntimeGuard("a")
        // The guard does not stop an already-running daemon after SIGKILL; it rejects new starts.
        f.ownerLive = false
        XCTAssertThrowsError(try f.engine.packageRuntimeGuard("a"))
        f.ownerLive = true
        f.ownerTicks = 2  // New configure operation; the persisted owner's birth remains stale.
        _ = try f.hook(.configure, incoming)
        XCTAssertTrue(f.runner.running.contains(f.engine.serviceBackend.name("a")))
        XCTAssertTrue(try XCTUnwrap(f.engine.readPackageState()?.instances.first).wasRunning)
    }

    func testPolicyDeniedAuthenticationLeavesInstanceStoppedWithoutClaimingReadiness() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let (incoming, bytes) = try f.next("0.1.0-poc.16")
        _ = try f.hook(.preinst, incoming)
        try bytes.write(to: f.manifestURL)
        f.denyAuthentication = true
        let result = try f.hook(.configure, incoming)
        XCTAssertTrue(result.contains("1 stopped by policy"))
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
        XCTAssertEqual(try f.engine.readReceipt("a")?.state, .active)
        XCTAssertEqual(f.runner.bootstraps, 1)
    }

    func testStoppedProvenanceChangePinsCurrentFullRecipeWithoutStartingOrChangingCanonicalData() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        _ = try f.hook(.prermUpgrade)
        f.denyAuthentication = true
        XCTAssertFalse(try f.engine.packagePolicyAllowsStart("a", role: .authentication))
        var receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(DocumentExtractionPayload.pinned)) as? [String: Any])
        var identity = try XCTUnwrap(object["identity"] as? [String: Any])
        identity["converter"] =
            "tractanda.docling-native.v2-idefics3-gelu-f32+linux-raster." + String(repeating: "a", count: 64)
        identity["runtimeRevision"] = String(repeating: "b", count: 40)
        object["identity"] = identity
        receipt.documentExtraction = try JSONDecoder().decode(
            DocumentExtractionPayload.self,
            from: JSONSerialization.data(withJSONObject: object))
        receipt.documentScratchDirectory = f.engine.roots.work.appendingPathComponent("a/scratch").path
        try f.engine.writeReceipt(receipt)
        let before = try f.canonicalBytes()
        let current = try f.engine.verifyBundle(at: f.engine.packagePayload)
        // Isolate the stopped-receipt transition. Full incoming payload validation
        // belongs to configure's preceding gate and the separate native package test.
        let incomingManifest = BundleManifest(
            version: "0.1.0-poc.16.2", platform: current.platform,
            arch: current.arch, files: current.files, documentExtraction: .pinned,
            canonicalFormats: current.canonicalFormats)
        let incoming = SetupPackageCompatibility(
            manifestSHA256: Fixture.digest(try JSONEncoder().encode(incomingManifest)),
            version: incomingManifest.version, arch: current.arch,
            canonicalFormats: try XCTUnwrap(current.canonicalFormats), documentExtraction: .pinned)
        try f.engine.configureStoppedPackageInstance(&receipt, manifest: incomingManifest, incoming: incoming)
        let saved = try XCTUnwrap(f.engine.readReceipt("a"))
        XCTAssertEqual(saved.documentExtraction, .pinned)
        XCTAssertEqual(saved.manifestSHA256, incoming.manifestSHA256)
        XCTAssertEqual(saved.state, .active)
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertTrue(f.runner.enabled.isEmpty)
        XCTAssertEqual(f.runner.bootstraps, 1)
        XCTAssertEqual(try f.canonicalBytes(), before)
    }

    func testStoppedPackageUsesSharedProvisionedEmbeddingCommand() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        _ = try f.hook(.prermUpgrade)
        var receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        receipt.embedding = .granite
        let old = try f.engine.serviceBackend.systemdDefinition(
            instance: "a", role: .embeddings, arguments: ["/old/embedding"])
        try f.engine.writeProtected(old, to: f.engine.embeddingDefinitionURL("a"), mode: 0o644)
        receipt.embeddingDefinitionSHA256 = Fixture.digest(old)
        try f.engine.writeReceipt(receipt)
        let artifact = ModelArtifactManifest(
            identifier: "granite-embedding-311m-multilingual-r2", repository: "example/model",
            revision: String(repeating: "a", count: 40),
            files: [.init(path: "config.json", size: 1, sha256: String(repeating: "b", count: 64))])
        let catalog = try JSONEncoder().encode(ModelProvisioningCatalog(artifacts: [artifact]))
        let catalogURL = f.engine.packagePayload.appendingPathComponent("models/manifest.json")
        try FileManager.default.createDirectory(
            at: catalogURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try catalog.write(to: catalogURL)
        let prior = try JSONDecoder().decode(BundleManifest.self, from: Data(contentsOf: f.manifestURL))
        let manifest = BundleManifest(
            version: prior.version, platform: prior.platform, arch: prior.arch, files: prior.files,
            embedding: .granite, canonicalFormats: prior.canonicalFormats,
            modelProvisioningManifestPath: "models/manifest.json",
            modelProvisioningManifestSHA256: Fixture.digest(catalog))
        try JSONEncoder().encode(manifest).write(to: f.manifestURL)
        let incoming = SetupPackageCompatibility(
            manifestSHA256: Fixture.digest(try Data(contentsOf: f.manifestURL)), version: manifest.version,
            arch: manifest.arch, canonicalFormats: try XCTUnwrap(manifest.canonicalFormats))
        try f.engine.configureStoppedPackageInstance(&receipt, manifest: manifest, incoming: incoming)
        let text = String(decoding: try Data(contentsOf: f.engine.embeddingDefinitionURL("a")), as: UTF8.self)
        XCTAssertTrue(text.contains("models"))
        XCTAssertTrue(text.contains("granite-embedding-311m-multilingual-r2"))
        XCTAssertTrue(text.contains(artifact.directory(in: f.engine.roots.models).path))
        XCTAssertFalse(
            text.contains(
                f.engine.packagePayload.appendingPathComponent(EmbeddingPayload.granite.modelDirectory).path))
        XCTAssertTrue(f.runner.running.isEmpty)
    }

    func testStoppedDocumentRemovalOrUnknownSemanticsPreservesReceiptAndCanonicalData() throws {
        for unknownSemantics in [false, true] {
            let f = try fixture()
            try f.configureFresh()
            try f.install()
            _ = try f.hook(.prermUpgrade)
            var receipt = try XCTUnwrap(f.engine.readReceipt("a"))
            var object = try XCTUnwrap(
                JSONSerialization.jsonObject(
                    with: JSONEncoder().encode(DocumentExtractionPayload.pinned)) as? [String: Any])
            if unknownSemantics {
                var identity = try XCTUnwrap(object["identity"] as? [String: Any])
                identity["preprocessing"] = "unsupported-preprocessing-v99"
                object["identity"] = identity
            }
            receipt.documentExtraction = try JSONDecoder().decode(
                DocumentExtractionPayload.self,
                from: JSONSerialization.data(withJSONObject: object))
            try f.engine.writeReceipt(receipt)
            let beforeReceipt = try Data(contentsOf: f.engine.receiptURL("a"))
            let before = try f.canonicalBytes()
            let current = try f.engine.verifyBundle(at: f.engine.packagePayload)
            let incomingManifest = BundleManifest(
                version: "0.1.0-poc.16.2", platform: current.platform,
                arch: current.arch, files: current.files,
                documentExtraction: unknownSemantics ? .pinned : nil,
                canonicalFormats: current.canonicalFormats)
            let incoming = SetupPackageCompatibility(
                manifestSHA256: Fixture.digest(try JSONEncoder().encode(incomingManifest)),
                version: incomingManifest.version, arch: current.arch,
                canonicalFormats: try XCTUnwrap(current.canonicalFormats),
                documentExtraction: incomingManifest.documentExtraction)
            XCTAssertThrowsError(
                try f.engine.configureStoppedPackageInstance(
                    &receipt, manifest: incomingManifest, incoming: incoming))
            XCTAssertEqual(try Data(contentsOf: f.engine.receiptURL("a")), beforeReceipt)
            XCTAssertEqual(try f.canonicalBytes(), before)
            XCTAssertTrue(f.runner.running.isEmpty)
        }
    }

    func testPackageRemovalPreservesProgramAndCanonicalBytesAndReinstallDoesNotBootstrap() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let before = try f.canonicalBytes()
        let incoming = try f.engine.installedPackageCompatibility()
        _ = try f.hook(.remove)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .removed)
        XCTAssertEqual(try f.engine.readReceipt("a")?.state, .removed)
        XCTAssertTrue(f.engine.exists(f.manifestURL))  // Only dpkg removes package-owned files.
        XCTAssertEqual(try f.canonicalBytes(), before)
        XCTAssertTrue(f.runner.running.isEmpty)
        _ = try f.hook(.preinst, incoming)
        _ = try f.hook(.configure, incoming)
        XCTAssertEqual(try f.engine.readReceipt("a")?.state, .active)
        XCTAssertEqual(f.runner.bootstraps, 1)
        XCTAssertEqual(try f.canonicalBytes(), before)
    }

    func testPreparedAdoptionVerifierRejectsStandaloneStoreWithoutChangingIdentity() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        let before = try f.canonicalBytes()
        XCTAssertThrowsError(
            try ItemStore.verifyPreparedReplicaForSetup(
                root: URL(fileURLWithPath: receipt.store),
                indexDirectory: URL(fileURLWithPath: receipt.indexDirectory),
                expectedStoreID: "00000000-0000-1000-8000-000000000001",
                expectedReplicaID: "00000000-0000-1000-8000-000000000002"))
        XCTAssertEqual(try f.canonicalBytes(), before)
    }

    func testUnownedManagedUnitBlocksPackageConfigurationAndOverwriteAdmission() throws {
        let f = try fixture()
        f.runner.foreignUnit = "tractanda-server-foreign.service"
        XCTAssertThrowsError(try f.configureFresh())
        XCTAssertNil(try f.engine.readPackageState())
        f.runner.foreignUnit = nil
        try f.configureFresh()
        try f.install()
        f.runner.foreignUnit = "tractanda-server-foreign.service"
        XCTAssertThrowsError(try f.hook(.prermUpgrade))
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
    }

    func testOlderDebCannotReplaceFailedPayloadWhenActualCanonicalRequirementHasAdvanced() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let current = try f.engine.installedPackageCompatibility()
        let receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        let store = URL(fileURLWithPath: receipt.store)
        let before = try XCTUnwrap(CanonicalReaderRequirement.load(root: store, ownerUID: getuid()))
        XCTAssertFalse(before.capabilities.contains(PersonalSyncValidation.capability))
        let olderSupport = CanonicalFormatSupport(
            readerLevel: before.minimumReaderLevel, writerLevel: before.minimumReaderLevel,
            read: before.recordFormats, write: before.recordFormats,
            capabilities: before.capabilities, writeCapabilities: before.capabilities)
        XCTAssertNoThrow(try olderSupport.require(before))
        let oldManifest = try JSONDecoder().decode(BundleManifest.self, from: Data(contentsOf: f.manifestURL))
        let previousManifest = BundleManifest(
            version: "0.1.0-poc.14", platform: "linux", arch: current.arch,
            files: oldManifest.files, canonicalFormats: olderSupport)
        let older = SetupPackageCompatibility(
            manifestSHA256: Fixture.digest(try JSONEncoder().encode(previousManifest)),
            version: previousManifest.version, arch: current.arch, canonicalFormats: olderSupport)
        let captured = try f.engine.preparePackageUpgrade(incoming: current)
        // Explicit failed-after-unpack recovery fixture: original reader was admitted for the real
        // captured requirement, actual bytes now support current, and the original running intent survives.
        var failed = try SetupPackageState(original: older, instances: captured.instances)
        failed.incoming = current
        failed.observed = current
        failed.phase = .failed
        try f.engine.writePackageState(failed)
        try CanonicalReaderRequirement.withWriterLock(root: store, ownerUID: getuid()) {
            try CanonicalReaderRequirement.beforePersonalSyncPublication(
                root: store, ownerUID: getuid())
        }
        let raised = try XCTUnwrap(CanonicalReaderRequirement.load(root: store, ownerUID: getuid()))
        XCTAssertEqual(raised.minimumReaderLevel, CanonicalFormatSupport.personalWorkgroup.readerLevel)
        XCTAssertEqual(raised.minimumReaderLevel, before.minimumReaderLevel)
        XCTAssertEqual(raised.storeID, before.storeID)
        XCTAssertTrue(Set(before.capabilities).isSubset(of: Set(raised.capabilities)))
        XCTAssertTrue(raised.capabilities.contains(PersonalSyncValidation.capability))
        XCTAssertThrowsError(try olderSupport.require(raised))
        let canonical = try f.canonicalBytes()
        XCTAssertThrowsError(try f.hook(.preinst, older))
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .failed)
        XCTAssertEqual(try f.engine.readPackageState()?.observed, current)
        XCTAssertEqual(try f.engine.sha256(f.manifestURL), current.manifestSHA256)
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertEqual(try f.canonicalBytes(), canonical)
    }

    func testReaderFirstDowngradeRechecksPreparedFeatureFenceBeforeUnpack() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let installed = try f.engine.installedPackageCompatibility()
        let receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        let store = URL(fileURLWithPath: receipt.store)
        let before = try XCTUnwrap(CanonicalReaderRequirement.load(root: store, ownerUID: getuid()))
        let full = CanonicalFormatSupport.current
        let gated = [CanonicalFormatSupport.extendedDocTags, SetupCanonicalPublishing.readerFence]
        let previous = SetupPackageCompatibility(
            manifestSHA256: String(repeating: "b", count: 64),
            version: SetupDocTagsPackageTransition.source, arch: installed.arch,
            canonicalFormats: .init(
                readerLevel: full.readerLevel, writerLevel: full.writerLevel, read: full.read,
                write: full.write,
                capabilities: full.capabilities.filter { !gated.contains($0) },
                writeCapabilities: full.writeCapabilities.filter { !gated.contains($0) }))
        XCTAssertNoThrow(try previous.canonicalFormats.require(before))
        XCTAssertNoThrow(try f.engine.preflightPackageUpgrade(previous))

        // Simulate the exact durable reader floor left by a local prepare, before any new page.
        let fence = CanonicalReaderRequirement(
            storeID: before.storeID, minimumReaderLevel: before.minimumReaderLevel,
            recordFormats: before.recordFormats, capabilities: Set(before.capabilities + gated).sorted())
        try CanonicalReaderRequirement.withWriterLock(root: store, ownerUID: getuid()) {
            try JSONEncoder().encode(fence).write(to: store.appendingPathComponent("canonical-reader.json"))
        }
        let canonical = try f.canonicalBytes()
        XCTAssertThrowsError(try f.hook(.preinst, previous)) {
            XCTAssertEqual(($0 as? TractandaError)?.code, "incompatibleCanonicalReader")
        }
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .failed)
        XCTAssertEqual(try f.engine.sha256(f.manifestURL), installed.manifestSHA256)
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertEqual(try f.canonicalBytes(), canonical)
    }

    func testDifferingSupportRoleRunningOrBootIntentIsRejectedBeforeAnyMutation() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let auth = f.engine.serviceBackend.name("a", role: .authentication)
        for runningDiffers in [true, false] {
            if runningDiffers { f.runner.running.remove(auth) } else { f.runner.enabled.remove(auth) }
            let before = try Data(contentsOf: f.engine.packageStateURL)
            let calls = f.runner.calls.count
            XCTAssertThrowsError(try f.hook(.prermUpgrade))
            XCTAssertEqual(try Data(contentsOf: f.engine.packageStateURL), before)
            XCTAssertFalse(f.runner.calls.dropFirst(calls).contains { $0.dropFirst().first == "disable" })
            f.runner.running.insert(auth)
            f.runner.enabled.insert(auth)
        }
    }

    func testInterruptedOwnedDefinitionPublicationReconcilesDesiredBytesAndRetries() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let incoming = try f.engine.installedPackageCompatibility()
        _ = try f.hook(.preinst, incoming)
        var receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        let file = f.engine.definitionURL("a")
        let desired = try Data(contentsOf: file) + Data("# owned desired definition\n".utf8)
        f.engine.packageDefinitionMutation = { _, _, _ in
            throw SetupError("fixture interrupted after owned write")
        }
        XCTAssertThrowsError(try f.engine.publishPackageDefinition(desired, role: .server, receipt: &receipt))
        let interrupted = try XCTUnwrap(f.engine.readReceipt("a"))
        XCTAssertNotNil(interrupted.packageDefinitions?["server"])
        XCTAssertEqual(try Data(contentsOf: file), desired)
        XCTAssertNotEqual(interrupted.definitionSHA256, Fixture.digest(desired))
        f.engine.packageDefinitionMutation = nil
        _ = try f.hook(.configure, incoming)
        XCTAssertNil(try f.engine.readReceipt("a")?.packageDefinitions)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .committed)
        XCTAssertTrue(f.runner.running.contains(f.engine.serviceBackend.name("a")))
    }

    func testInterruptedDefinitionRecoveryRejectsForeignBytesAndUnintendedAbsence() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let incoming = try f.engine.installedPackageCompatibility()
        _ = try f.hook(.preinst, incoming)
        var receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        let file = f.engine.definitionURL("a")
        let desired = try Data(contentsOf: file) + Data("# desired\n".utf8)
        f.engine.packageDefinitionMutation = { _, _, _ in throw SetupError("fixture write interruption") }
        XCTAssertThrowsError(try f.engine.publishPackageDefinition(desired, role: .server, receipt: &receipt))
        f.engine.packageDefinitionMutation = nil
        try Data("foreign definition\n".utf8).write(to: file)
        XCTAssertThrowsError(try f.hook(.configure, incoming))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "foreign definition\n")
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try f.hook(.configure, incoming))
        XCTAssertNotNil(try f.engine.readReceipt("a")?.packageDefinitions?["server"])
        try desired.write(to: file)
        _ = try f.hook(.configure, incoming)
        XCTAssertNil(try f.engine.readReceipt("a")?.packageDefinitions)
    }

    func testInterruptedOwnedRemovalAcceptsOnlyIntendedAbsenceThenCompletesOnRetry() throws {
        let f = try fixture()
        try f.configureFresh()
        try f.install()
        let canonical = try f.canonicalBytes()
        f.engine.packageDefinitionMutation = { _, role, removing in
            if role == .server && removing { throw SetupError("fixture interrupted after owned removal") }
        }
        XCTAssertThrowsError(try f.hook(.remove))
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .failed)
        XCTAssertNotNil(try f.engine.readReceipt("a")?.packageDefinitions?["server"])
        XCTAssertFalse(f.engine.exists(f.engine.definitionURL("a")))
        let foreign = Data("foreign recreation\n".utf8)
        try foreign.write(to: f.engine.definitionURL("a"))
        XCTAssertThrowsError(try f.hook(.remove))
        XCTAssertEqual(try Data(contentsOf: f.engine.definitionURL("a")), foreign)
        try FileManager.default.removeItem(at: f.engine.definitionURL("a"))
        f.engine.packageDefinitionMutation = nil
        _ = try f.hook(.remove)
        XCTAssertEqual(try f.engine.readPackageState()?.phase, .removed)
        XCTAssertEqual(try f.engine.readReceipt("a")?.state, .removed)
        XCTAssertNil(try f.engine.readReceipt("a")?.packageDefinitions)
        XCTAssertTrue(f.runner.running.isEmpty)
        XCTAssertEqual(try f.canonicalBytes(), canonical)
    }

    func testPersonalPreparedAdoptionPreservesIdentityProfileItemsKeysAndPolicyWithoutBootstrap() throws {
        let f = try fixture()
        try f.configureFresh()
        let (identity, item, credential) = try f.personalReplica()
        f.verifyAdoptionAsFixtureCustodian()
        let target = f.engine.roots.data.appendingPathComponent("a")
        let key = try PeerCredentialStore.path(
            peerID: credential.binding.peerID, configurationDigest: credential.binding.configurationDigest
        ).joined(separator: "/")
        let paths = [
            ReplicaIdentity.name, ".tractanda-store-identity.json", PersonalWorkgroupProfile.name,
            PersonalSyncConfiguration.pendingName, key,
        ]
        let preserved = try paths.map { try Data(contentsOf: target.appendingPathComponent($0)) }
        let canonical = try f.canonicalBytes().filter { $0.key.contains("/items/") }
        XCTAssertFalse(canonical.isEmpty)
        let wrong = try UUID.makeVersion1().uuidString.lowercased()
        for pins in [(wrong, identity.replicaID), (identity.storeID, wrong)] {
            XCTAssertThrowsError(
                try f.engine.install(
                    f.options(selection: .prepared(storeID: pins.0, replicaID: pins.1))))
            XCTAssertNil(try f.engine.readReceipt("a"))
        }
        try f.engine.install(
            f.options(
                selection: .prepared(
                    storeID: identity.storeID, replicaID: identity.replicaID)))
        XCTAssertEqual(f.runner.bootstraps, 0)
        let receipt = try XCTUnwrap(f.engine.readReceipt("a"))
        XCTAssertEqual(receipt.state, .active)
        XCTAssertEqual(receipt.preparedStoreID, identity.storeID)
        XCTAssertEqual(receipt.preparedReplicaID, identity.replicaID)
        try f.engine.packageRuntimeGuard("a")
        XCTAssertEqual(try paths.map { try Data(contentsOf: target.appendingPathComponent($0)) }, preserved)
        XCTAssertEqual(try f.canonicalBytes().filter { $0.key.contains("/items/") }, canonical)
        let reopened = try ItemStore.openInitialized(
            root: target, indexDirectory: URL(fileURLWithPath: receipt.indexDirectory))
        let current = try reopened.withAccess(forUID: getuid()) { try reopened.get(item.itemID) }
        XCTAssertEqual(current, item)
        XCTAssertEqual(current.fields["permissions"], item.fields["permissions"])
        try f.requireTinyCapacity()
    }

    func testPreparedAdoptionRejectsPendingTargetWithoutBootstrapOrIdentityReplacement() throws {
        let f = try fixture()
        try f.configureFresh()
        let enrollment = try f.preparedTarget(activate: false)
        f.verifyAdoptionAsFixtureCustodian()
        let before = try f.canonicalBytes()
        let prep = enrollment.preparation
        XCTAssertThrowsError(
            try f.engine.install(
                f.options(selection: .prepared(storeID: prep.commonStoreID, replicaID: prep.targetReplicaID)))
        )
        XCTAssertEqual(try f.canonicalBytes(), before)
        XCTAssertNil(try f.engine.readReceipt("a"))
        XCTAssertEqual(f.runner.bootstraps, 0)
        XCTAssertTrue(f.runner.running.isEmpty)
    }

    func testPersonalPreparedAdoptionRejectsDamagedCurrentProfileWithoutRepairOrBootstrap() throws {
        let f = try fixture()
        try f.configureFresh()
        let (identity, _, _) = try f.personalReplica()
        f.verifyAdoptionAsFixtureCustodian()
        let profile = f.engine.roots.data.appendingPathComponent("a")
            .appendingPathComponent(PersonalWorkgroupProfile.name)
        let invalid = Data("{}".utf8)
        try invalid.write(to: profile)
        let before = try f.canonicalBytes()
        XCTAssertThrowsError(
            try f.engine.install(
                f.options(
                    selection: .prepared(
                        storeID: identity.storeID, replicaID: identity.replicaID))))
        XCTAssertEqual(try Data(contentsOf: profile), invalid)
        XCTAssertEqual(try f.canonicalBytes(), before)
        XCTAssertNil(try f.engine.readReceipt("a"))
        XCTAssertEqual(f.runner.bootstraps, 0)
        XCTAssertTrue(f.runner.running.isEmpty)
    }

}
