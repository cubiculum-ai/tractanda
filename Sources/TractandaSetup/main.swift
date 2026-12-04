import CTractandaPlatform
import Foundation
import TractandaCore

let usage = """
    Usage: tractanda-setup plan|install|upgrade|status|start|stop|restart|uninstall [options]

    Options: --bundle PATH --name NAME --owner OS_USER --empty|--sample --port PORT
             --data-root PATH --index-root PATH --uuid-node MAC
             --document-profile 258m|v2-500m|v2-2b (plan/install/upgrade)
             --peer-runtime-configuration INPUT_JSON | --disable-peer-runtime | --outbound-peer-sync
             --new-instance-only (fresh-target plan/install only)
             Install: --fresh-personal-target --store-id UUID
             Linux install also: --first-source | --adopt-prepared --store-id UUID --replica-id UUID
    """

func printJSON<T: Encodable>(_ value: T) throws {
    let data = try JSONEncoder().encode(value)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([10]))
}

func parse() throws -> (String, SetupOptions, URL?, URL?) {
    var args = Array(CommandLine.arguments.dropFirst())
    let peerRuntimeArguments = try SetupPeerRuntimeArguments.parse(args)
    args = peerRuntimeArguments.remainingArguments
    guard let command = args.first else { throw SetupError(usage) }
    args.removeFirst()
    var name = "default"
    var owner: String?
    var mode: SetupOptions.Mode = .empty
    var selectedMode = false
    var newInstanceOnly = false
    var port = 48_728
    var bundle =
        SetupPlatform.host == .linux
        ? SetupRoots(platform: .linux).software.appendingPathComponent("current")
        : URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .deletingLastPathComponent()
    var dataRoot: URL?
    var indexRoot: URL?
    var node: String?
    var selection: String?
    var selectedStore: String?
    var selectedReplica: String?
    var documentProfile: DocumentModelProfile?
    while let flag = args.first {
        args.removeFirst()
        switch flag {
        case "--name", "--owner", "--bundle", "--port", "--data-root", "--index-root", "--uuid-node",
            "--store-id", "--replica-id", "--document-profile":
            guard let value = args.first else { throw SetupError("Missing value for \(flag).") }
            args.removeFirst()
            switch flag {
            case "--name": name = value
            case "--owner": owner = value
            case "--bundle": bundle = URL(fileURLWithPath: value, isDirectory: true)
            case "--port":
                guard let parsed = Int(value) else { throw SetupError("Port must be numeric.") }
                port = parsed
            case "--data-root": dataRoot = URL(fileURLWithPath: value, isDirectory: true)
            case "--index-root": indexRoot = URL(fileURLWithPath: value, isDirectory: true)
            case "--store-id":
                guard selectedStore == nil else { throw SetupError("Duplicate store pin.") }
                selectedStore = value
            case "--replica-id":
                guard selectedReplica == nil else { throw SetupError("Duplicate replica pin.") }
                selectedReplica = value
            case "--document-profile":
                guard documentProfile == nil, let profile = DocumentModelProfile(rawValue: value) else {
                    throw SetupError("Choose one document profile from 258m, v2-500m and v2-2b.")
                }
                documentProfile = profile
            default: node = value
            }
        case "--first-source", "--adopt-prepared", "--fresh-personal-target":
            guard selection == nil else { throw SetupError("Choose exactly one store selection.") }
            selection = flag
        case "--new-instance-only":
            guard !newInstanceOnly else { throw SetupError("Duplicate new-instance-only selection.") }
            newInstanceOnly = true
        case "--sample", "--empty":
            guard !selectedMode else { throw SetupError("Choose exactly one initial content mode.") }
            selectedMode = true
            mode = flag == "--sample" ? .sample : .empty
        default: throw SetupError("Unknown option: \(flag)")
        }
    }
    let storeSelection: SetupOptions.StoreSelection
    if selection == "--adopt-prepared" {
        guard let selectedStore, let selectedReplica else {
            throw SetupError("Prepared adoption needs independent --store-id and --replica-id UUIDv1 pins.")
        }
        storeSelection = .prepared(storeID: selectedStore, replicaID: selectedReplica)
    } else if selection == "--fresh-personal-target" {
        guard let selectedStore, selectedReplica == nil else {
            throw SetupError("Fresh target requires only --store-id.")
        }
        storeSelection = .freshPersonalTarget(storeID: selectedStore)
    } else {
        guard selectedStore == nil, selectedReplica == nil else {
            throw SetupError("Identity pins require explicit store selection.")
        }
        storeSelection = selection == "--first-source" ? .standalone : .unconfigured
    }
    if newInstanceOnly, !["plan", "install"].contains(command) {
        throw SetupError("New-instance-only selection requires plan or install.")
    }
    if selection != nil, !["plan", "install", "upgrade"].contains(command) {
        throw SetupError("Store selection applies only to explicit plan/install/upgrade.")
    }
    if documentProfile != nil, !["plan", "dry-run", "install", "upgrade"].contains(command) {
        throw SetupError("Document profile selection requires plan, install or upgrade.")
    }
    return (
        command,
        SetupOptions(
            name: name, owner: owner, mode: mode, port: port, bundle: bundle, uuidNode: node,
            peerRuntime: peerRuntimeArguments.action, storeSelection: storeSelection,
            newInstanceOnly: newInstanceOnly, documentProfile: documentProfile),
        dataRoot, indexRoot
    )
}

func installStartupCancellationHandlers() throws {
    guard tractanda_start_signals() == 0 else {
        throw SetupError("Cannot install startup cancellation handlers.")
    }
    var unblocked = sigset_t()
    sigemptyset(&unblocked)
    sigaddset(&unblocked, SIGINT)
    sigaddset(&unblocked, SIGTERM)
    pthread_sigmask(SIG_UNBLOCK, &unblocked, nil)
}

do {
    // Root-owned directory modes are explicit; private files are separately created 0600.
    // In particular the fd-anchored runtime root must be born 0755 without a path chmod.
    if getuid() == 0 { _ = umask(0o022) }
    let internalArguments = Array(CommandLine.arguments.dropFirst())
    if internalArguments.contains("--help") {
        print(usage)
        exit(0)
    }
    if internalArguments.first == "--layout17-prepare" {
        guard internalArguments.count == 6, internalArguments[1] == "--instance",
            internalArguments[3] == "--bundle", internalArguments[5] == "--coordinated-maintenance",
            internalArguments[4].hasPrefix("/")
        else {
            throw SetupError(
                "Use --layout17-prepare --instance NAME --bundle ABSOLUTE_PATH --coordinated-maintenance.")
        }
        print(
            try SetupEngine().prepareLayout17(
                instance: internalArguments[2],
                bundle: URL(fileURLWithPath: internalArguments[4])))
        exit(0)
    }
    if internalArguments.first == "--layout17-complete" {
        guard internalArguments.count == 4, internalArguments[1] == "--instance",
            internalArguments[3] == "--all-members-upgraded"
        else {
            throw SetupError("Use --layout17-complete --instance NAME --all-members-upgraded.")
        }
        print(try SetupEngine().completeLayout17(instance: internalArguments[2]))
        exit(0)
    }
    if let package = try SetupPackageArguments.parse(internalArguments) {
        #if os(Linux)
            let configuresServices = package.action == .configure
            if configuresServices { try installStartupCancellationHandlers() }
            do {
                defer { if configuresServices { tractanda_restore_signals() } }
                print(try SetupEngine().packageLifecycle(package))
            }
        #else
            print(try SetupEngine().packageLifecycle(package))
        #endif
        exit(0)
    }
    if internalArguments.first == "--verify-prepared-target" {
        guard internalArguments.count == 5, getuid() != 0, getuid() == tractanda_uid(),
            getuid() == (try SystemAccountDirectory().user(named: SetupPlatform.host.serviceUser)).uid
        else {
            throw SetupError("Prepared target inspection requires the existing non-root service custodian.")
        }
        try ItemStore.verifyPersonalSyncReplicaForSetup(
            root: URL(fileURLWithPath: internalArguments[1]),
            indexDirectory: URL(fileURLWithPath: internalArguments[2]), expectedStoreID: internalArguments[3],
            expectedReplicaID: internalArguments[4])
        print("Selected personal replica custody, identity pins and initialized opening verified.")
        exit(0)
    }
    if internalArguments == ["--migrate-system-layout"] {
        print(try SetupLayoutMigration(engine: SetupEngine()).run())
        exit(0)
    }
    if internalArguments.first == "--prepare-managed-runtime" {
        guard internalArguments.count == 2 else { throw SetupError("Invalid runtime preparation request.") }
        try SetupEngine().prepareManagedRuntime(internalArguments[1])
        print("Managed runtime directory prepared.")
        exit(0)
    }
    if internalArguments == ["--canonical-format-support"] {
        try printJSON(CanonicalFormatSupport.current)
        exit(0)
    }
    #if os(Linux)
        if internalArguments == ["--linux-build-os"] {
            print(LinuxBuildBaseline.compiled.rawValue)
            exit(0)
        }
        if internalArguments.first == "--configure-stopped-bundled-embedding" {
            let uid = getuid()
            guard internalArguments.count == 4, uid != 0, uid == tractanda_uid(),
                uid == (try SystemAccountDirectory().user(named: SetupPlatform.host.serviceUser)).uid,
                internalArguments[1].hasPrefix("/"), internalArguments[2].utf8.count <= 88_000,
                internalArguments[3].utf8.count <= 88_000,
                let previous = Data(base64Encoded: internalArguments[2]),
                let candidate = Data(base64Encoded: internalArguments[3])
            else {
                throw SetupError("Stopped bundled runtime configuration requires existing service custody.")
            }
            try StoppedBundledEmbeddingUpgrade.apply(
                root: URL(fileURLWithPath: internalArguments[1]).resolvingSymlinksInPath(), ownerUID: uid,
                expected: previous, candidate: candidate)
            print("Stopped bundled runtime configuration verified.")
            exit(0)
        }
    #endif
    if internalArguments.first == "--canonical-reader-admit", internalArguments.count == 2 {
        let root = URL(fileURLWithPath: internalArguments[1]).resolvingSymlinksInPath()
        try printJSON(
            CanonicalReaderRequirement.withWriterLock(root: root, ownerUID: getuid()) {
                try ItemStore.personalWorkgroupUpgradeRequirement(root: root, ownerUID: getuid())
            })
        exit(0)
    }
    if let target = try PeerTargetActivationArguments.parse(internalArguments) {
        guard getuid() != 0, getuid() == tractanda_uid() else {
            throw SetupError("Finite target activation requires matching non-root real/effective custody.")
        }
        guard tractanda_start_signals() == 0 else {
            throw SetupError("Cannot install finite target cancellation handlers.")
        }
        // Process-global handlers belong to this standalone command exactly once.
        do {
            defer { tractanda_restore_signals() }
            try PeerTargetEnrollment.run(
                root: URL(fileURLWithPath: target.root), pin: target.pin,
                inputFD: STDIN_FILENO, outputFD: STDOUT_FILENO)
        }
        exit(0)
    }
    if internalArguments.first == "--prepare-peer-target" {
        guard internalArguments.count == 4 else {
            throw SetupError(
                "Use --prepare-peer-target ROOT STORE_UUID SOURCE_REPLICA_UUID as the existing service user.")
        }
        // The finite helper also requires effective UID == this real UID != 0.
        // OS invocation selects custody; this is never a canonical administrator claim.
        let uid = getuid()
        let preparation = try PeerTargetPreparation.run(
            root: internalArguments[1], commonStoreID: internalArguments[2],
            sourceReplicaID: internalArguments[3], requiredOwnerUID: uid)
        FileHandle.standardOutput.write(preparation)
        exit(0)
    }
    if internalArguments.first == "--bootstrap-store" {
        guard internalArguments.count == 5 || internalArguments.count == 6, getuid() != 0,
            getuid() == tractanda_uid(),
            getuid() == (try SystemAccountDirectory().user(named: SetupPlatform.host.serviceUser)).uid
        else { throw SetupError("Store initialization must run as the service account.") }
        let identity = try StoreBootstrap.initialize(
            store: URL(fileURLWithPath: internalArguments[1]),
            indexDirectory: URL(fileURLWithPath: internalArguments[2]),
            owner: internalArguments[3], instance: internalArguments[4],
            commonStoreID: internalArguments.count == 6 ? internalArguments[5] : nil)
        if let identity { print(identity.replicaID) }
        exit(0)
    }
    let (command, options, dataRoot, indexRoot) = try parse()
    if let node = options.uuidNode {
        // Setup issues UUIDv1s for its installation receipt before launching the
        // service. Use the same explicit issuer for both processes.
        guard setenv("TRACTANDA_UUID_NODE", node, 1) == 0 else {
            throw SetupError("Cannot configure the UUID node for Setup.")
        }
        _ = try UUIDHardwareNode.current()
    }
    let base = SetupRoots()
    let roots = SetupRoots(platform: base.platform, data: dataRoot, indexes: indexRoot)
    let waitsForStartup = ["install", "upgrade", "start", "restart"].contains(command)
    if waitsForStartup { try installStartupCancellationHandlers() }
    defer { if waitsForStartup { tractanda_restore_signals() } }
    let engine = SetupEngine(roots: roots)
    switch command {
    case "plan", "dry-run": try printJSON(engine.plan(options))
    case "install": try engine.install(options)
    case "upgrade": try engine.install(options, upgrade: true)
    case "status": print(try engine.status(options))
    case "start": try engine.start(options)
    case "stop": try engine.stop(options)
    case "restart": try engine.restart(options)
    case "uninstall": try engine.uninstall(options)
    default: throw SetupError(usage)
    }
} catch {
    let message = (error as? TractandaError)?.description ?? String(describing: error)
    FileHandle.standardError.write(Data("tractanda-setup: \(message)\n".utf8))
    exit(1)
}
