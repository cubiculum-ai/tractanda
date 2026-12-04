import CTractandaPlatform
import Foundation
import TractandaCore
import TractandaKanban
import TractandaServer
import TractandaWeb

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

let usage = """
    Tractanda — experimental local item server

      tractanda [--profile NAME | --socket PATH] cluster invite [--hostname DNS] [--fallback-host DNS] [--out PRIVATE_FILE] [--resume] [--json]
      tractanda cluster join --prepare-new NAME --hostname TARGET_DNS [--code-file PRIVATE_FILE] [--no-wait] [--json]
      tractanda [--profile NAME | --socket PATH] cluster join --hostname TARGET_DNS [--replace-expired] [--code-file PRIVATE_FILE] [--no-wait] [--json]
      tractanda [--profile NAME | --socket PATH] cluster join-status|resume [--operation-id UUID] [--json]
      tractanda [--profile NAME | --socket PATH] cluster status [--json]
      tractanda [--profile NAME | --socket PATH] cluster features
      tractanda [--profile NAME | --socket PATH] cluster enable-feature FEATURE
      tractanda [--profile NAME | --socket PATH] document-runtime status|unload [--json]
      tractanda inspect-doclang FILE|- [--json]
      tractanda [--profile NAME | --socket PATH] memory recall --binding FILE [--limit N] [--json]
      tractanda [--profile NAME | --socket PATH] memory remember --binding FILE --fields FILE --journal NEWDIR [--json]
      tractanda [--profile NAME | --socket PATH] memory checkpoint --binding FILE --expected-revision UUID --fields FILE --journal NEWDIR [--json]
      tractanda [--profile NAME | --socket PATH] memory resume JOURNAL [--json]
      tractanda memory report JOURNAL [--json]
      tractanda import limits
      tractanda import preview --adapter directory|okf|codex|claude --source DIR --namespace TOKEN --out PLAN [--limits PRIVATE_JSON] [--json]
      tractanda [--profile NAME | --socket PATH] import inspect PLAN [--json]
      tractanda [--profile NAME | --socket PATH] import apply PLAN --journal NEWDIR [--json]
      tractanda [--profile NAME | --socket PATH] import resume JOURNAL [--json]
      tractanda import report JOURNAL [--json]
      tractanda [--profile NAME | --socket PATH] export-memory --namespace TOKEN --out NEWDIR [--json]
      tractanda init STORE [--index-directory PATH]
      tractanda personal-peer ...                 (low-level personal peer repair; run without arguments for syntax)
      tractanda inspect-content STORE [--owner OS_USER] [--output PRIVATE_JSON]
      tractanda activate-content STORE TAGGED_CONFIG_JSON --index-directory PATH
      tractanda seed STORE [--index-directory PATH]
      tractanda configure-access STORE TAGGED_CONFIG_JSON OPERATION_ID [--index-directory PATH]
      tractanda serve STORE SOCKET [--max-requests N] [--index-directory PATH]
      tractanda daemon STORE SOCKET [--index-directory PATH] [--http-port PORT|--no-http] [--public-jmap-config ABSOLUTE_JSON_PATH] [--managed] [--document-converter PATH --document-model-directory PATH --document-scratch-directory PATH [--document-profile 258m|v2-500m|v2-2b]] [--document-worker-idle-seconds N] [--document-inspect-seconds N] [--document-model-load-seconds N] [--document-page-seconds N] [--document-no-progress-seconds N] [--document-termination-grace-seconds N] [--attachment-upload-idle-seconds N] [--attachment-staged-byte-quota N] [--attachment-minimum-free-bytes N] [--rebuild-no-progress-seconds N] [--view ID | --project-root ID --status-root ID [--project ID]]
      tractanda connections list|add|default|remove ...
      tractanda service prepare|install|activate|start|stop|status|uninstall ...
      tractanda models prefetch|status|import|run --manifest PATH --storage PATH [--artifact ID] [--from DIRECTORY] [-- EXECUTABLE ARGS...]
      tractanda uuid-v1 [COUNT]
      tractanda uuid-node
      tractanda inspect-uuid UUID
      tractanda --default COMMAND ARGUMENTS...
      tractanda --profile NAME COMMAND ARGUMENTS...
      tractanda --socket PATH COMMAND ARGUMENTS...
      tractanda request SOCKET [JSON_FILE]          (otherwise reads stdin)
      tractanda call SOCKET METHOD [ARGUMENTS_JSON] (otherwise reads stdin)
      tractanda info SOCKET
      tractanda [--profile NAME | --socket PATH] peer status
      tractanda [--profile NAME | --socket PATH] peer enrollment ... (historical prepared-target repair, not native pairing)
      tractanda [--profile NAME | --socket PATH] peer credential register ... (historical credential repair)
      tractanda describe SOCKET [TOPIC]           (overview, types, or properties)
      tractanda extracted-text SOCKET ITEM_ID... (bounded source text and current citation locators)
      tractanda get SOCKET ITEM_ID...
      tractanda item-state SOCKET ITEM_ID...
      tractanda conflicts SOCKET [LIMIT] [CURSOR]
      tractanda resolve-conflict SOCKET REQUEST_JSON
      tractanda query SOCKET EXPRESSION
      tractanda search SOCKET LITERAL_PHRASE
      tractanda history SOCKET ITEM_ID
      tractanda resolve SOCKET ITEM_ID PATH [ISO_TIMESTAMP]
      tractanda create SOCKET CLASS SUBJECT OPERATION_ID [BODY]
      tractanda edit SOCKET ITEM_ID BASE_REVISION OPERATION_ID FIELDS_JSON
      tractanda retype SOCKET ITEM_ID BASE_REVISION OPERATION_ID CLASS
      tractanda delete|restore|copy SOCKET ITEM_ID BASE_REVISION OPERATION_ID
      tractanda include|exclude|reset SOCKET ITEM_ID BASE_REVISION OPERATION_ID CATEGORY_ID
      tractanda criteria SOCKET ITEM_ID BASE_REVISION OPERATION_ID EXPRESSION
      tractanda attachment SOCKET begin ITEM_ID BASE_REVISION OPERATION_ID FILE [MEDIA_TYPE]
      tractanda attachment SOCKET resume RECEIPT_ID
      tractanda attachment SOCKET status UPLOAD_ID
      tractanda attachment SOCKET abort RECEIPT_ID_OR_UPLOAD_ID
      tractanda document-job SOCKET start ITEM_ID BASE_REVISION ATTACHMENT_ID OPERATION_ID
      tractanda document-job SOCKET status|cancel|resume|discard JOB_ID
      tractanda document-job SOCKET list [AFTER_JOB_ID|-] [LIMIT]
      tractanda document-job SOCKET rebase JOB_ID BASE_REVISION
      tractanda document-job SOCKET page JOB_ID PAGE_NUMBER
      tractanda attach SOCKET ITEM_ID BASE_REVISION OPERATION_ID FILE [MEDIA_TYPE]
      tractanda attachments SOCKET ITEM_ID [REVISION_ID]
      tractanda export-attachment SOCKET ITEM_ID ATTACHMENT_ID DESTINATION [REVISION_ID] [--resume-directory PRIVATE_STAGE] [--max-staged-bytes BYTES]
      tractanda extract-attachment SOCKET ITEM_ID BASE_REVISION OPERATION_ID ATTACHMENT_ID
      tractanda attachment-document SOCKET ITEM_ID ATTACHMENT_ID [--revision REVISION_ID] [--page N] [--max-bytes N]
      tractanda detach SOCKET ITEM_ID BASE_REVISION OPERATION_ID ATTACHMENT_ID
      tractanda export-item SOCKET ITEM_ID DESTINATION_DIRECTORY
      tractanda rebuild SOCKET [OPERATION_ID]
      tractanda rebuild-status SOCKET [JOB_ID]
      tractanda rebuild-cancel SOCKET JOB_ID
      tractanda kanban SOCKET VIEW_ITEM_ID
      tractanda export-kanban SOCKET VIEW_ITEM_ID HTML_OR_JSON_FILE
      tractanda install-categories SOCKET TEMPLATE_JSON IANA_TIME_ZONE
      tractanda capture-preview SOCKET REQUEST_JSON [AT_TIMESTAMP]
      tractanda capture-commit SOCKET PLAN_JSON
      tractanda capture-note SOCKET SUBJECT BODY OPERATION_ID [--preview]
      tractanda web SOCKET VIEW_ITEM_ID [--port N] [--session-file PATH]
      tractanda web SOCKET INITIAL_PROJECT_ID --project-root CATEGORY_ID --status-root CATEGORY_ID [--port N] [--session-file PATH]
      tractanda learning-status|learn|learning-reset SOCKET CATEGORY_ID
      tractanda suggest SOCKET CATEGORY_ID [EXPRESSION]
      tractanda suggest-categories SOCKET ITEM_ID [CATEGORY_ID...]
      tractanda learning-settings SOCKET CATEGORY_ID BASE_REVISION OPERATION_ID TAGGED_SETTINGS_JSON
      tractanda feedback SOCKET ITEM_ID BASE_REVISION OPERATION_ID CATEGORY_ID ACTION [MODEL_ID]
      tractanda semantic-status SOCKET
      tractanda semantic-configure SOCKET EXPECTED_CONFIG_ID_OR_- CONFIGURATION_JSON
      tractanda semantic-rebuild|semantic-reset SOCKET CONFIGURATION_ID OPERATION_ID
      tractanda semantic-search SOCKET TEXT
      tractanda semantic-results SOCKET QUERY_ID

    Feedback actions: accept, exclude, negative, dismiss, clear.
    Learning reset preserves canonical assignments and feedback. Use call for pagination.

    Fields use tagged JSON values, e.g. {"phone":{"type":"text","value":"123"}}.
    Item mutations require an operation ID; reuse identical arguments when retrying.
    Local access configuration replaces current settings without creating an item revision.
    Fresh stores use the personal/workgroup profile and admit the creating OS account.
    configure-access changes current local OS user/group policy; cluster manages normal native pairing.
    Pairing codes use private terminal/file input and output, never secret argv or ordinary JSON.
    personal-peer and historical peer enrollment tools are repair interfaces, not the normal join flow.
    Set TRACTANDA_SERVER_USER to pin another account's daemon identity. This is not network JMAP.
    """

func output(_ data: Data) {
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([10]))
}
func jsonObject<T: Encodable>(_ value: T) throws -> Any {
    try JSONSerialization.jsonObject(with: JSON.encode(value))
}
typealias CLIRequestSender = (ServerConnection, Data, LocalTransport.ResponseWait) throws -> Data

func call(
    _ connection: ServerConnection, _ method: String, _ args: Any,
    responseWait: LocalTransport.ResponseWait = .untilCompletion,
    sendForTesting: CLIRequestSender? = nil, argumentsAreWire: Bool = false
) throws -> Data {
    let request: [String: Any] = [
        "using": ["urn:ietf:params:jmap:core", ItemService.capability],
        "methodCalls": [[method, args, "cli"]],
    ]
    let bytes = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
    let sender: (Data) throws -> Data = { request in
        if let sendForTesting { return try sendForTesting(connection, request, responseWait) }
        return try connection.send(request, responseWait: responseWait)
    }
    let response = try NativeClientContext(transport: sender).send(
        bytes, argumentEncoding: argumentsAreWire ? .wire : .canonical, transport: sender)
    return try NativeMethodResult.unwrap(response, method: method, callID: "cli")
}
func run() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    var options = ConnectionOptions()
    let hasConnectionOptions =
        args.first.map { ["--default", "--profile", "--socket", "--no-start"].contains($0) } ?? false
    try options.consume(&args)
    guard let command = args.first else {
        print(usage)
        return
    }
    if ["help", "--help", "-h"].contains(command) {
        print(usage)
        return
    }
    if try memoryWorkflowCommand(
        args,
        client: {
            let connection = try options.resolve()
            return (ItemClient(connection: connection), connection.socketPath)
        }, emit: output)
    {
        return
    }
    if try memoryImportCommand(
        args,
        client: {
            let connection = try options.resolve()
            return (ItemClient(connection: connection), connection.socketPath)
        }, emit: output)
    {
        return
    }
    if command == "inspect-doclang" {
        guard !hasConnectionOptions else {
            throw TractandaError("usage", "inspect-doclang reads a local transcript.")
        }
        try inspectDocLang(Array(args.dropFirst()))
        return
    }
    if try contentCommand(args, hasConnectionOptions: hasConnectionOptions) { return }
    if try personalPeerCommand(args, options: options, hasConnectionOptions: hasConnectionOptions) { return }
    if command == "uuid-v1" || command == "inspect-uuid" || command == "uuid-node" {
        guard !hasConnectionOptions else {
            throw TractandaError("usage", "UUID utilities run locally, without a connection profile.")
        }
        if command == "uuid-node" {
            guard args.count == 1 else { throw TractandaError("usage", "Use uuid-node without arguments.") }
            let node = try UUIDHardwareNode.current()
            output(
                try JSONSerialization.data(
                    withJSONObject: [
                        "node": node.address, "source": node.source,
                        "interface": node.interfaceName ?? "", "isBuiltIn": node.isBuiltIn,
                    ], options: [.prettyPrinted, .sortedKeys]))
        } else if command == "uuid-v1" {
            guard args.count <= 2, let count = args.count == 2 ? Int(args[1]) : 1,
                (1...10_000).contains(count)
            else { throw TractandaError("usage", "Use uuid-v1 with a count from 1 through 10000.") }
            output(try JSON.encode((0..<count).map { _ in try UUID.makeVersion1().uuidString.lowercased() }))
        } else {
            guard args.count == 2, let uuid = UUID(uuidString: args[1]) else {
                throw TractandaError("usage", "Use inspect-uuid with a UUIDv1 value.")
            }
            let components = try UUIDVersion1Components(uuid)
            let result: [String: Any] = [
                "uuid": uuid.uuidString.lowercased(), "version": 1,
                "timestamp100Nanoseconds": String(components.timestamp),
                "timestampUTC": components.timestampUTC,
                "clockSequence": components.clockSequence, "node": components.nodeAddress,
                "nodeUsesGeneratedAddress": components.isGeneratedNode,
                "nodeIsLocallyAdministered": components.isLocallyAdministeredNode,
            ]
            output(
                try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]))
        }
        return
    }
    if try handleConnectionCommand(args) { return }
    if let activation = try peerEnrollmentActivateOptions(arguments: args, options: options) {
        guard tractanda_start_signals() == 0 else {
            throw TractandaError("cancelled", "Cannot install finite workflow cancellation handlers.")
        }
        defer { tractanda_restore_signals() }
        output(try activation.execute())
        return
    }
    if let enrollment = try peerEnrollmentOptions(arguments: args, options: options) {
        output(try enrollment.execute())
        return
    }
    if let credentialOptions = try peerCredentialRegistrationOptions(arguments: args, options: options) {
        let input = try PeerPrivateCredentialInput.capture(path: credentialOptions.filePath)
        let connection = try credentialOptions.connection.resolve()
        output(
            try NativePeerCredentialRegistration.register(
                connection: connection,
                input: input,
                permittedOrigins: credentialOptions.permittedOrigins,
                operationID: credentialOptions.operationID))
        return
    }
    if try clusterEnrollmentCommand(arguments: args, options: options) { return }
    if try clusterStatusCommand(arguments: args, options: options) { return }
    if try documentRuntimeCommand(arguments: args, options: options) { return }
    if let statusOptions = try peerStatusOptions(arguments: args, options: options) {
        output(try call(statusOptions.resolve(), PeerOperatorStatus.nativeMethod, [:]))
        return
    }
    let isStoreCommand = ["init", "seed", "serve", "configure-access"].contains(command)
    var selectedConnection: ServerConnection?
    if hasConnectionOptions {
        guard !isStoreCommand else {
            throw TractandaError("usage", "Connection options apply to client commands.")
        }
        selectedConnection = try options.resolve()
        args.insert(selectedConnection!.socketPath, at: 1)
    } else if args.count == 1, command == "info" {
        selectedConnection = try options.resolve()
        args.append(selectedConnection!.socketPath)
    }
    func require(_ count: Int) throws {
        guard args.count >= count else { throw TractandaError("usage", usage) }
    }
    try require(2)
    if isStoreCommand {
        var indexDirectory: URL?
        if let option = args.firstIndex(of: "--index-directory") {
            guard args.indices.contains(option + 1), !args[option + 1].hasPrefix("--"),
                args.dropFirst(option + 1).firstIndex(of: "--index-directory") == nil
            else { throw TractandaError("usage", usage) }
            indexDirectory = URL(fileURLWithPath: args[option + 1], isDirectory: true)
            args.removeSubrange(option...(option + 1))
        }
        let isManaged = command == "serve" && args.contains("--managed")
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        let store: ItemStore
        if command == "init"
            || (command == "seed"
                && !FileManager.default.fileExists(
                    atPath: root.appendingPathComponent("canonical-reader.json").path))
        {
            store = try ItemStore.initializeFresh(root: root, indexDirectory: indexDirectory)
        } else {
            store = try ItemStore.openInitialized(root: root, indexDirectory: indexDirectory)
        }
        if command == "init" {
            output(try JSON.encode(["store": store.root.path, "state": store.state]))
            return
        }
        if command == "seed" {
            output(try JSON.encode(store.withAccess(forUID: store.ownerUID) { try DemoFixture.seed(store) }))
            return
        }
        if command == "configure-access" {
            try require(4)
            let value = try JSON.decode(ItemValue.self, Data(contentsOf: URL(fileURLWithPath: args[2])))
            guard !args[3].isEmpty, args[3].utf8.count <= 200, !args[3].contains("\0") else {
                throw TractandaError("invalidArguments", "Supply a bounded configuration request label.")
            }
            try store.withAccess(forUID: store.ownerUID) { try store.configurePersonalAccess(value) }
            output(
                try JSONSerialization.data(
                    withJSONObject: [
                        "state": store.state, "configured": true,
                        "persistenceProfile": store.persistenceProfile,
                    ], options: [.sortedKeys]))
            return
        }
        try require(3)
        var maxRequests: Int?
        if isManaged {
            guard args.count == 4, args[3] == "--managed" else { throw TractandaError("usage", usage) }
        } else if args.count > 3 {
            guard args.count == 5, args[3] == "--max-requests", let n = Int(args[4]), n > 0 else {
                throw TractandaError("usage", usage)
            }
            maxRequests = n
        }
        FileHandle.standardError.write(
            Data("Serving \(store.root.path) at \(args[2]) as UID \(store.ownerUID).\n".utf8))
        try LocalTransport.serve(
            ItemService(store: store), socket: args[2], maxRequests: maxRequests, isManaged: isManaged)
        return
    }
    let socket = args[1]
    let connection = try selectedConnection ?? ConnectionPreferences().resolve(socketPath: socket)
    switch command {
    case "capture-preview":
        try require(3)
        guard args.count <= 4 else { throw TractandaError("usage", usage) }
        let request = try JSON.decode(CommitRequest.self, Data(contentsOf: URL(fileURLWithPath: args[2])))
        output(
            try JSON.encode(
                ItemClient(connection: connection).prepareCapture(
                    CapturePreparation(request: request, at: args.count == 4 ? args[3] : nil))))
    case "capture-commit":
        guard args.count == 3 else { throw TractandaError("usage", usage) }
        let plan = try JSON.decode(CapturePlan.self, Data(contentsOf: URL(fileURLWithPath: args[2])))
        output(try JSON.encode(ItemClient(connection: connection).commitCapture(plan)))
    case "capture-note":
        guard args.count == 5 || (args.count == 6 && args[5] == "--preview") else {
            throw TractandaError("usage", usage)
        }
        let client = ItemClient(connection: connection)
        let plan = try client.prepareCapture(
            CapturePreparation(
                request: CommitRequest(
                    classID: "Item", changes: ["subject": .text(args[2]), "body": .text(args[3])],
                    operationID: args[4])))
        if args.count == 6 || !plan.canCommit {
            output(try JSON.encode(plan))
        } else {
            // Emit the frozen plan before writing, so an uncertain result is recoverable.
            FileHandle.standardError.write(try JSON.encode(plan))
            FileHandle.standardError.write(Data("\n".utf8))
            output(try JSON.encode(client.commitCapture(plan)))
        }
    case "describe":
        guard args.count <= 3 else { throw TractandaError("usage", usage) }
        output(
            try call(connection, "TractandaStore/describe", ["topic": args.count > 2 ? args[2] : "overview"]))
    case "extracted-text":
        try require(3)
        output(
            try call(
                connection, "TractandaItem/extractedText",
                ["ids": Array(args.dropFirst(2)), "projection": "source"]))
    case "extract-attachment":
        try require(6)
        output(
            try JSON.encode(
                ItemClient(connection: connection).extractAttachmentText(
                    itemID: args[2],
                    expectedRevisionID: args[3], attachmentID: args[5], operationID: args[4])))
    case "attachment-document":
        try require(4)
        var revisionID: String?
        var pageNumber: Int?
        var maxBytes = 1_048_576
        var seenDocumentOptions: Set<String> = []
        var index = 4
        while index < args.count {
            guard index + 1 < args.count else { throw TractandaError("usage", usage) }
            let option = args[index]
            let value = args[index + 1]
            guard seenDocumentOptions.insert(option).inserted else { throw TractandaError("usage", usage) }
            switch option {
            case "--revision":
                guard revisionID == nil, !value.hasPrefix("--") else { throw TractandaError("usage", usage) }
                revisionID = value
            case "--page":
                guard pageNumber == nil, let parsed = Int(value), parsed > 0 else {
                    throw TractandaError("usage", usage)
                }
                pageNumber = parsed
            case "--max-bytes":
                guard let parsed = Int(value), (4096...2_097_152).contains(parsed) else {
                    throw TractandaError("usage", usage)
                }
                maxBytes = parsed
            default: throw TractandaError("usage", usage)
            }
            index += 2
        }
        var readArguments: [String: Any] = ["itemID": args[2], "attachmentID": args[3], "maxBytes": maxBytes]
        if let revisionID { readArguments["revisionID"] = revisionID }
        if let pageNumber { readArguments["pageNumber"] = pageNumber }
        output(try call(connection, "TractandaAttachment/document", readArguments))
    case "attachment", "document-job":
        try AttachmentCommand.run(
            [command] + Array(args.dropFirst(2)),
            transport: CoreAttachmentCommandTransport(client: ItemClient(connection: connection)),
            source: CoreAttachmentCommandSource(),
            receipts: AttachmentReceiptStore.configured(endpoint: connection.socketPath), emit: output)
    case "attach":
        try require(6)
        output(
            try JSON.encode(
                AttachmentFiles.attach(
                    client: ItemClient(connection: connection), source: URL(fileURLWithPath: args[5]),
                    itemID: args[2], expectedRevisionID: args[3], operationID: args[4],
                    mediaType: args.count > 6 ? args[6] : "application/octet-stream")))
    case "attachments":
        try require(3)
        output(
            try JSON.encode(
                ItemClient(connection: connection).listAttachments(
                    itemID: args[2], revisionID: args.count > 3 ? args[3] : nil)))
    case "export-attachment":
        try require(5)
        let destination = URL(fileURLWithPath: args[4])
        var tail = Array(args.dropFirst(5))
        let revisionID = tail.first.flatMap { $0.hasPrefix("--") ? nil : $0 }
        if revisionID != nil { tail.removeFirst() }
        var stage: String?
        var maximum: Int64 = 8 * 1024 * 1024 * 1024
        var maximumSpecified = false
        while !tail.isEmpty {
            guard tail.count >= 2 else {
                throw TractandaError("invalidArguments", "Missing download option value.")
            }
            switch tail[0] {
            case "--resume-directory" where stage == nil: stage = tail[1]
            case "--max-staged-bytes" where !maximumSpecified:
                guard let value = Int64(tail[1]), value > 0 else {
                    throw TractandaError("invalidArguments", "Use a positive staging byte quota.")
                }
                maximum = value
                maximumSpecified = true
            default: throw TractandaError("invalidArguments", "Unknown or repeated download option.")
            }
            tail.removeFirst(2)
        }
        let descriptor: AttachmentDescriptor
        if let stage {
            guard let revisionID else {
                throw TractandaError("invalidArguments", "Resumable export requires an explicit REVISION_ID.")
            }
            descriptor = try AttachmentFiles.exportResumable(
                connection: connection, itemID: args[2], attachmentID: args[3], destination: destination,
                revisionID: revisionID, resumeDirectory: URL(fileURLWithPath: stage),
                policy: AttachmentDownloadPolicy(maximumStagedBytes: maximum))
        } else {
            guard !maximumSpecified else {
                throw TractandaError("invalidArguments", "Staging quota requires --resume-directory.")
            }
            descriptor = try AttachmentFiles.export(
                client: ItemClient(connection: connection), itemID: args[2], attachmentID: args[3],
                destination: destination, revisionID: revisionID)
        }
        output(try JSON.encode(descriptor))
    case "detach":
        try require(6)
        output(
            try JSON.encode(
                ItemClient(connection: connection).detachAttachment(
                    itemID: args[2], expectedRevisionID: args[3], attachmentID: args[5], operationID: args[4])
            ))
    case "export-item":
        try require(4)
        let client = ItemClient(connection: connection)
        let destination = URL(fileURLWithPath: args[3], isDirectory: true)
        let revision = try ItemDirectoryExport.export(
            client: client, itemID: args[2], destination: destination)
        output(
            try JSON.encode([
                "itemID": revision.itemID, "revisionID": revision.revisionID, "exportedTo": destination.path,
            ]))
    case "install-categories":
        try require(4)
        let template = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2])))
        output(
            try call(
                connection, "TractandaCategory/installTemplate", ["template": template, "timeZone": args[3]]))
    case "learning-status", "learn", "learning-reset":
        try require(3)
        let method = command == "learn" ? "train" : command == "learning-reset" ? "reset" : "status"
        output(try call(connection, "TractandaLearning/\(method)", ["categoryID": args[2]]))
    case "suggest":
        try require(3)
        var arguments: [String: Any] = ["categoryID": args[2]]
        if args.count > 3 { arguments["expression"] = args[3] }
        output(try call(connection, "TractandaLearning/suggest", arguments))
    case "suggest-categories":
        try require(3)
        var arguments: [String: Any] = ["itemID": args[2]]
        if args.count > 3 { arguments["categoryIDs"] = Array(args.dropFirst(3)) }
        output(try call(connection, "TractandaLearning/categories", arguments))
    case "learning-settings":
        try require(6)
        output(
            try call(
                connection, "TractandaLearning/settings",
                [
                    "categoryID": args[2], "expectedRevisionID": args[3], "operationID": args[4],
                    "settings": try JSONSerialization.jsonObject(with: Data(args[5].utf8)),
                ]))
    case "feedback":
        try require(7)
        var arguments = [
            "itemID": args[2], "expectedRevisionID": args[3], "operationID": args[4],
            "categoryID": args[5], "action": args[6],
        ]
        if args.count > 7 { arguments["modelID"] = args[7] }
        output(try call(connection, "TractandaLearning/feedback", arguments))
    case "kanban", "export-kanban":
        try require(command == "kanban" ? 3 : 4)
        let snapshot = try KanbanRepository(client: ItemClient(connection: connection)).snapshot(for: args[2])
        if command == "kanban" {
            output(try JSON.encode(snapshot))
            return
        }
        let destination = URL(fileURLWithPath: args[3])
        let data =
            try destination.pathExtension.lowercased() == "html"
            ? KanbanPage.render(snapshot: snapshot) : JSON.encode(snapshot)
        try data.write(to: destination, options: .atomic)
        output(try JSON.encode(["exportedTo": destination.path, "viewItemID": args[2]]))
    case "web":
        try require(3)
        var port = 0
        var sessionFile: URL?
        var projectRootID: String?
        var statusRootID: String?
        var position = 3
        while position < args.count {
            guard position + 1 < args.count else { throw TractandaError("usage", usage) }
            switch args[position] {
            case "--port":
                guard let value = Int(args[position + 1]), (0...65535).contains(value) else {
                    throw TractandaError("usage", usage)
                }
                port = value
            case "--session-file": sessionFile = URL(fileURLWithPath: args[position + 1])
            case "--project-root": projectRootID = args[position + 1]
            case "--status-root": statusRootID = args[position + 1]
            default: throw TractandaError("usage", usage)
            }
            position += 2
        }
        var createdSessionFile: URL?
        defer { if let createdSessionFile { try? FileManager.default.removeItem(at: createdSessionFile) } }
        guard (projectRootID == nil) == (statusRootID == nil) else { throw TractandaError("usage", usage) }
        let board: LocalWebServer.BoardConfiguration
        if let projectRootID, let statusRootID {
            board = .init(
                projectBoard: .init(
                    initialProjectID: args[2], projectRootID: projectRootID, statusRootID: statusRootID))
        } else {
            board = .init(viewItemID: args[2])
        }
        try LocalWebServer.serve(connection: connection, board: board, port: port) { session in
            if let sessionFile {
                let parent = sessionFile.deletingLastPathComponent()
                try FileManager.default.createDirectory(
                    at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let attributes = try FileManager.default.attributesOfItem(atPath: parent.path)
                guard (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
                    ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0
                else {
                    throw TractandaError(
                        "unsafeSessionFile", "Use a private, owned directory for the web session file.")
                }
                try JSON.encode(session).write(to: sessionFile, options: .withoutOverwriting)
                createdSessionFile = sessionFile
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: sessionFile.path)
                output(
                    try JSON.encode([
                        "sessionFile": sessionFile.path,
                        "address": session.url.components(separatedBy: "#")[0],
                    ]))
            } else {
                output(try JSON.encode(session))
            }
        }
    case "request":
        let input =
            try args.count > 2
            ? Data(contentsOf: URL(fileURLWithPath: args[2])) : FileHandle.standardInput.readToEnd() ?? Data()
        output(try connection.send(input))
    case "call":
        try require(3)
        let input = try args.count > 3 ? Data(args[3].utf8) : FileHandle.standardInput.readToEnd() ?? Data()
        output(
            try call(connection, args[2], JSONSerialization.jsonObject(with: input), argumentsAreWire: true))
    case "info":
        output(try call(connection, "TractandaStore/info", [:]))
    case "rebuild":
        let operationID = args.count > 2 ? args[2] : Identifier.make()
        output(try call(connection, "TractandaStore/rebuild", ["operationID": operationID]))
    case "rebuild-status":
        output(
            try call(connection, "TractandaStore/rebuildStatus", args.count > 2 ? ["jobID": args[2]] : [:]))
    case "rebuild-cancel":
        try require(3)
        output(try call(connection, "TractandaStore/rebuildCancel", ["jobID": args[2]]))
    case "get":
        try require(3)
        output(try call(connection, "TractandaItem/get", ["ids": Array(args.dropFirst(2))]))
    case "item-state":
        try require(3)
        let ids = Array(args.dropFirst(2))
        guard ids.count <= 64, Set(ids).count == ids.count else {
            throw TractandaError("invalidArguments", "item-state accepts at most 64 distinct IDs.")
        }
        for id in ids { try Identifier.validate(id) }
        output(try call(connection, "TractandaItem/state", ["ids": ids]))
    case "conflicts":
        try require(2)
        guard args.count <= 4 else { throw TractandaError("usage", usage) }
        let limit = args.count > 2 ? Int(args[2]) : nil
        if args.count > 2, limit == nil {
            throw TractandaError("invalidArguments", "limit must be an integer.")
        }
        guard (1...256).contains(limit ?? 64) else {
            throw TractandaError("invalidArguments", "limit must be 1 through 256.")
        }
        let cursor = args.count > 3 ? args[3] : nil
        if let cursor, cursor.isEmpty || cursor.utf8.count > 8_192 {
            throw TractandaError("invalidArguments", "cursor must contain 1 through 8192 UTF-8 bytes.")
        }
        var request: [String: Any] = ["limit": limit ?? 64]
        if let cursor { request["cursor"] = cursor }
        output(try call(connection, "TractandaItem/conflicts", request))
    case "resolve-conflict":
        guard args.count == 3 else { throw TractandaError("usage", usage) }
        let request = try JSON.decode(
            ResolveConflictRequest.self, Data(contentsOf: URL(fileURLWithPath: args[2])))
        try Identifier.validate(request.itemID)
        guard !request.expectedStateToken.isEmpty, request.expectedStateToken.utf8.count <= 8_192,
            !request.reviewedFrontier.isEmpty, request.reviewedFrontier.count <= 1024,
            Set(request.reviewedFrontier).count == request.reviewedFrontier.count,
            !request.operationID.isEmpty, request.operationID.utf8.count <= 200,
            !request.operationID.contains("\0"), Set(request.unset).count == request.unset.count,
            Set(request.changes.keys).isDisjoint(with: request.unset)
        else { throw TractandaError("invalidArguments", "Invalid conflict resolution request.") }
        for id in request.reviewedFrontier { try Identifier.validate(id) }
        let requestObject = try JSONSerialization.jsonObject(with: JSON.encode(request))
        output(try call(connection, "TractandaItem/resolveConflict", requestObject))
    case "query", "search":
        try require(3)
        output(
            try call(
                connection, "TractandaItem/query",
                ["filter": [command == "query" ? "expression" : "text": args[2]], "calculateTotal": true])
        )
    case "history":
        try require(3)
        output(try call(connection, "TractandaItem/history", ["itemID": args[2]]))
    case "semantic-status":
        output(try call(connection, "TractandaSemantic/status", [:]))
    case "semantic-configure":
        try require(5)
        var request: [String: Any] = [
            "configuration": try JSONSerialization.jsonObject(with: Data(args[4].utf8))
        ]
        if args[3] != "-" { request["expectedConfigurationID"] = args[3] }
        output(try call(connection, "TractandaSemantic/configure", request))
    case "semantic-rebuild", "semantic-reset":
        try require(4)
        output(
            try call(
                connection,
                command == "semantic-rebuild" ? "TractandaSemantic/rebuild" : "TractandaSemantic/reset",
                ["expectedConfigurationID": args[2], "operationID": args[3]]))
    case "semantic-search":
        try require(3)
        let started = try call(connection, "TractandaSemantic/search", ["text": args[2]])
        guard let object = try JSONSerialization.jsonObject(with: started) as? [String: Any],
            let queryID = object["queryID"] as? String
        else { throw TractandaError("protocolError", "Semantic search did not return a query ID.") }
        var result = started
        for _ in 0..<200 {
            result = try call(connection, "TractandaSemantic/results", ["queryID": queryID])
            let response = try JSONSerialization.jsonObject(with: result) as? [String: Any]
            if response?["state"] as? String != "pending" { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        output(result)
    case "semantic-results":
        try require(3)
        output(try call(connection, "TractandaSemantic/results", ["queryID": args[2]]))
    case "resolve":
        try require(4)
        var arguments = ["itemID": args[2], "path": args[3]]
        if args.count > 4 { arguments["at"] = args[4] }
        output(try call(connection, "TractandaItem/resolve", arguments))
    case "create":
        try require(5)
        var fields: [String: ItemValue] = ["subject": .text(args[3])]
        if args.count > 5 { fields["body"] = .text(args[5]) }
        let request = CommitRequest(classID: args[2], changes: fields, operationID: args[4])
        output(try call(connection, "TractandaItem/commit", jsonObject(request)))
    case "edit", "retype", "delete", "restore", "copy", "include", "exclude", "reset", "criteria":
        try require(5)
        var request = CommitRequest(
            action: .revise, itemID: args[2], expectedRevisionID: args[3], operationID: args[4])
        switch command {
        case "edit":
            try require(6)
            request.changes = try JSON.decode([String: ItemValue].self, Data(args[5].utf8))
        case "retype":
            try require(6)
            request.action = .retype
            request.classID = args[5]
        case "copy": request.action = .copy
        case "delete", "restore": request.changes["isDeleted"] = .boolean(command == "delete")
        case "criteria":
            try require(6)
            request.changes["selection"] = .object([
                "language": .text(SpotlightQuery.profile), "expression": .text(args[5]),
            ])
        default:
            try require(6)
            // Compose a whole-property edit from the specified immutable base. A later
            // concurrent edit still fails the guard; a retry reconstructs identical intent.
            let data = try call(
                connection, "TractandaRevision/get", ["ids": [args[3]]])
            let envelope = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let revision = try JSON.decode(
                Revision.self, JSONSerialization.data(withJSONObject: envelope["revision"]!))
            var overrides = revision.fields["categoryOverrides"]?.map ?? [:]
            overrides[args[5]] = command == "reset" ? nil : .text(command)
            request.changes["categoryOverrides"] = .object(overrides)
        }
        output(try call(connection, "TractandaItem/commit", jsonObject(request)))
    default: throw TractandaError("usage", usage)
    }
}

if CommandLine.arguments.dropFirst().first == "models" {
    do { try modelCommand(Array(CommandLine.arguments.dropFirst())) } catch {
        let failure = error as? TractandaError ?? TractandaError("error", String(describing: error))
        FileHandle.standardError.write((try? JSON.encode(failure)) ?? Data(failure.description.utf8))
        FileHandle.standardError.write(Data([10]))
        exit(1)
    }
} else if CommandLine.arguments.dropFirst().first == "daemon" {
    do { try await daemonCommand(Array(CommandLine.arguments.dropFirst())) } catch {
        let failure = error as? TractandaError ?? TractandaError("error", String(describing: error))
        FileHandle.standardError.write((try? JSON.encode(failure)) ?? Data(failure.description.utf8))
        FileHandle.standardError.write(Data([10]))
        exit(1)
    }
} else {
    do { try run() } catch {
        let failure = error as? TractandaError ?? TractandaError("error", String(describing: error))
        FileHandle.standardError.write((try? JSON.encode(failure)) ?? Data(failure.description.utf8))
        FileHandle.standardError.write(Data([10]))
        exit(1)
    }
}
