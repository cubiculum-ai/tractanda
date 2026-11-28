import CTractandaPlatform
import Foundation

/// The system manager is a platform detail; canonical admission and readiness stay in SetupEngine.
/// This is deliberately not the development user-service installer.
enum SetupServiceRole: String, Sendable {
    case server, embeddings, authentication
}

struct SetupSystemdState: Equatable {
    let loadState: String
    let activeState: String
    let fragmentPath: String
    let dropInPaths: String
    let needsReload: Bool
    let mainPID: Int32
    let unitFileState: String

    init(output: String) throws {
        let required: Set<String> = [
            "LoadState", "ActiveState", "FragmentPath", "DropInPaths",
            "NeedDaemonReload", "MainPID", "UnitFileState",
        ]
        guard output.utf8.count <= 16_384 else {
            throw SetupError("System service status exceeds its bound.")
        }
        var fields: [String: String] = [:]
        for line in output.split(separator: "\n") {
            guard let separator = line.firstIndex(of: "=") else {
                throw SetupError("Malformed system service status.")
            }
            let key = String(line[..<separator])
            let value = String(line[line.index(after: separator)...])
            guard required.contains(key), fields.updateValue(value, forKey: key) == nil,
                !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { throw SetupError("Unexpected or duplicate system service status field.") }
        }
        guard Set(fields.keys) == required,
            let pid = Int32(fields["MainPID"]!), pid >= 0,
            ["yes", "no"].contains(fields["NeedDaemonReload"]!)
        else { throw SetupError("Incomplete system service status.") }
        loadState = fields["LoadState"]!
        activeState = fields["ActiveState"]!
        fragmentPath = fields["FragmentPath"]!
        dropInPaths = fields["DropInPaths"]!
        needsReload = fields["NeedDaemonReload"] == "yes"
        mainPID = pid
        unitFileState = fields["UnitFileState"]!
    }

    var running: Bool { activeState == "active" && mainPID > 1 }

    func requireOwned(fragment: URL) throws {
        guard loadState == "loaded", fragmentPath == fragment.path, dropInPaths.isEmpty,
            !needsReload,
            ["enabled", "disabled", "static", "indirect", "enabled-runtime"].contains(unitFileState),
            ["active", "inactive", "failed", "activating", "deactivating"].contains(activeState)
        else {
            throw SetupError(
                "System service definition, overrides or loaded state differ from the owned registration.")
        }
        guard activeState != "active" || mainPID > 1 else {
            throw SetupError("Active system service has no verifiable main process.")
        }
        guard !["inactive", "failed"].contains(activeState) || mainPID == 0 else {
            throw SetupError("Stopped system service still reports a main process.")
        }
    }
}

struct SetupServiceBackend {
    let roots: SetupRoots
    let runner: any SetupProcessRunning
    var allowFixtureRuntimeRoot = false
    var shutdownSleep: () -> Void = { Thread.sleep(forTimeInterval: 0.1) }
    var shutdownCancelled: () -> Bool = { tractanda_stopping() != 0 }
    var shutdownReport: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }

    func name(_ instance: String, role: SetupServiceRole = .server) -> String {
        if roots.platform == .macos {
            let component = role == .authentication ? "authentication" : role.rawValue
            return "ai.tractanda." + component + "." + instance
        }
        return "tractanda-" + role.rawValue + "-" + instance + ".service"
    }

    func definitionURL(_ instance: String, role: SetupServiceRole = .server) -> URL {
        let suffix = roots.platform == .macos ? ".plist" : ""
        return roots.launchDefinitions.appendingPathComponent(name(instance, role: role) + suffix)
    }

    func label(_ instance: String, role: SetupServiceRole = .server) -> String {
        roots.platform == .macos ? "system/" + name(instance, role: role) : name(instance, role: role)
    }

    private func run(_ arguments: [String]) throws -> ProcessResult {
        try runner.run(
            roots.platform == .macos ? "/bin/launchctl" : "/usr/bin/systemctl",
            arguments, environment: [:])
    }

    private func successful(_ arguments: [String]) throws {
        try requireSuccess(run(arguments))
    }

    private func requireSuccess(_ result: ProcessResult) throws {
        guard result.status == 0 else {
            throw SetupError("System service command failed: " + result.output.prefix(4096))
        }
    }

    func systemdState(_ instance: String, role: SetupServiceRole = .server) throws -> SetupSystemdState {
        guard roots.platform == .linux else { throw SetupError("Systemd status requires Linux.") }
        let result = try run([
            "show", name(instance, role: role), "--no-pager",
            "--property=LoadState,ActiveState,FragmentPath,DropInPaths,NeedDaemonReload,MainPID,UnitFileState",
        ])
        // systemctl show may return nonzero for not-found. Parse the explicit state rather than
        // treating arbitrary manager errors as evidence that the unit is stopped.
        let state = try SetupSystemdState(output: result.output)
        guard
            result.status == 0
                || state.loadState == "not-found" && state.activeState == "inactive"
                    && state.mainPID == 0 && state.fragmentPath.isEmpty && state.dropInPaths.isEmpty
        else {
            throw SetupError("Cannot establish system service state.")
        }
        return state
    }

    func isRunning(_ instance: String, role: SetupServiceRole = .server) throws -> Bool {
        if roots.platform == .macos {
            return try run(["print", label(instance, role: role)]).status == 0
        }
        let state = try systemdState(instance, role: role)
        if state.loadState == "not-found" {
            guard state.activeState == "inactive", state.mainPID == 0, state.fragmentPath.isEmpty,
                state.dropInPaths.isEmpty
            else { throw SetupError("Missing system service has conflicting state.") }
            return false
        }
        try state.requireOwned(fragment: definitionURL(instance, role: role))
        // Transitional states cannot establish a quiescent writer or a ready daemon.
        guard state.activeState != "activating", state.activeState != "deactivating" else {
            throw SetupError("System service is still changing state.")
        }
        return state.running
    }

    func startupObservation(_ instance: String, role: SetupServiceRole = .server) throws
        -> SetupStartupWait.Observation
    {
        if roots.platform == .linux {
            let state = try systemdState(instance, role: role)
            try state.requireOwned(fragment: definitionURL(instance, role: role))
            let failure =
                ["failed", "inactive"].contains(state.activeState) && state.mainPID == 0
                ? "Owned startup service stopped: " + state.activeState : nil
            return .init(detail: "PID=\(state.mainPID) state=\(state.activeState)", failure: failure)
        }
        let result = try run(["print", label(instance, role: role)])
        guard result.status == 0 else {
            throw SetupError("Owned startup service disappeared: " + result.output.prefix(4096))
        }
        let lines = result.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let pidLine = lines.first { $0.hasPrefix("pid = ") }
        let state = lines.filter {
            $0.hasPrefix("state = ") || $0.hasPrefix("last exit code = ")
                || $0.hasPrefix("last terminating signal = ")
        }
        if pidLine == nil,
            state.contains(where: {
                ($0.hasPrefix("last exit code = ") || $0.hasPrefix("last terminating signal = "))
                    && !$0.contains("never exited")
            })
        {
            return .init(
                detail: state.joined(separator: "; "),
                failure: "Owned startup process exited: " + state.joined(separator: "; "))
        }
        var detail = ([pidLine].compactMap { $0 } + state).joined(separator: "; ")
        if let pidLine, let pid = Int32(pidLine.dropFirst(6)), pid > 1 {
            let process = try runner.run(
                "/bin/ps", ["-p", String(pid), "-o", "pid=,uid=,etime=,time=,%cpu=,rss=,comm="],
                environment: [:])
            detail += "; " + process.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return .init(detail: detail)
    }

    func status(_ instance: String, role: SetupServiceRole = .server) throws -> String {
        if roots.platform == .macos { return try run(["print", label(instance, role: role)]).output }
        let state = try systemdState(instance, role: role)
        try state.requireOwned(fragment: definitionURL(instance, role: role))
        return
            "LoadState=\(state.loadState)\nActiveState=\(state.activeState)\nMainPID=\(state.mainPID)\nUnitFileState=\(state.unitFileState)\n"
    }

    func mainPID(_ instance: String, role: SetupServiceRole) throws -> Int32? {
        if roots.platform == .linux {
            let state = try systemdState(instance, role: role)
            try state.requireOwned(fragment: definitionURL(instance, role: role))
            return state.running ? state.mainPID : nil
        }
        let result = try run(["print", label(instance, role: role)])
        guard result.status == 0,
            let line = result.output.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { $0.hasPrefix("pid = ") }),
            let pid = Int32(line.dropFirst(6)), pid > 1
        else { return nil }
        return pid
    }

    func reload() throws {
        if roots.platform == .linux { try successful(["daemon-reload"]) }
    }

    func load(_ instance: String, role: SetupServiceRole = .server, enableAtBoot: Bool = true) throws {
        if roots.platform == .macos {
            if try !isRunning(instance, role: role) {
                try successful(["enable", label(instance, role: role)])
                try successful(["bootstrap", "system", definitionURL(instance, role: role).path])
            }
            return
        }
        try reload()
        let before = try systemdState(instance, role: role)
        try before.requireOwned(fragment: definitionURL(instance, role: role))
        do {
            if enableAtBoot { try successful(["enable", name(instance, role: role)]) }
            // Wait for the systemd job, including its package runtime guard, before checking ownership.
            try requireSuccess(
                runner.runStartup(
                    "/usr/bin/systemctl", ["start", name(instance, role: role)], environment: [:]))
            let after = try systemdState(instance, role: role)
            try after.requireOwned(fragment: definitionURL(instance, role: role))
            guard after.running, after.unitFileState == (enableAtBoot ? "enabled" : "disabled") else {
                throw SetupError("System service did not enter its owned enabled/running state.")
            }
        } catch {
            // This never claims old-program rollback. Do not conceal failure to remove boot startup.
            let startupError = error
            do { try disable(instance, role: role) } catch {
                throw SetupError(
                    "System service startup failed and boot disablement could not be verified; administrator recovery is required. "
                        + startupError.localizedDescription + " " + error.localizedDescription)
            }
            throw startupError
        }
    }

    private func macProcess(_ pid: Int32) throws -> (birth: String, state: String)? {
        let result = try runner.run(
            "/bin/ps", ["-p", String(pid), "-o", "lstart=,stat="], environment: ["LC_ALL": "C"])
        guard result.output.utf8.count <= 4096 else {
            throw SetupError("Shutdown process status exceeds its bound.")
        }
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status == 1, output.isEmpty { return nil }
        let fields = output.split(whereSeparator: { $0.isWhitespace })
        guard result.status == 0, fields.count == 6, fields[5].utf8.count <= 32 else {
            throw SetupError("Cannot establish managed process incarnation during shutdown.")
        }
        return (fields.prefix(5).joined(separator: " "), String(fields[5]))
    }

    func unload(_ instance: String, role: SetupServiceRole = .server) throws {
        if roots.platform == .macos {
            let managed = try run(["print", label(instance, role: role)])
            guard managed.status == 0 else { return }
            let pid = managed.output.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("pid = ") }.flatMap { Int32($0.dropFirst(6)) }
            let captured = try pid.flatMap { $0 > 1 ? try macProcess($0) : nil }
            guard !shutdownCancelled() else {
                throw SetupError("Service shutdown cancelled by the operator.")
            }
            let stopped = try runner.runStartup(
                "/bin/launchctl", ["bootout", label(instance, role: role)], environment: [:])
            guard stopped.status == 0 else {
                throw SetupError("System service command failed: " + stopped.output.prefix(4096))
            }
            if let pid, let captured {
                var lastState = ""
                while true {
                    guard !shutdownCancelled() else {
                        throw SetupError("Service shutdown cancelled by the operator.")
                    }
                    do {
                        guard let current = try macProcess(pid), current.birth == captured.birth,
                            !current.state.hasPrefix("Z")
                        else { break }
                        if current.state != lastState {
                            shutdownReport(
                                "Shutdown: PID=\(pid) state=\(current.state); waiting for managed process exit."
                            )
                            lastState = current.state
                        }
                    } catch let timeout as SetupProcessTimeout {
                        if timeout.message != lastState {
                            shutdownReport("Shutdown observation: " + timeout.message)
                            lastState = timeout.message
                        }
                    }
                    shutdownSleep()
                }
            }
            return
        }
        let before = try systemdState(instance, role: role)
        if before.loadState == "not-found" {
            guard try !isRunning(instance, role: role) else {
                throw SetupError("Unowned system service is running.")
            }
            return
        }
        try before.requireOwned(fragment: definitionURL(instance, role: role))
        try successful(["stop", name(instance, role: role)])
        let after = try systemdState(instance, role: role)
        try after.requireOwned(fragment: definitionURL(instance, role: role))
        guard after.mainPID == 0, ["inactive", "failed"].contains(after.activeState) else {
            throw SetupError("System service did not stop; writer quiescence is unproved.")
        }
    }

    func enable(_ instance: String, role: SetupServiceRole = .server) throws {
        guard roots.platform == .linux else { return }
        let before = try systemdState(instance, role: role)
        try before.requireOwned(fragment: definitionURL(instance, role: role))
        try successful(["enable", name(instance, role: role)])
        let after = try systemdState(instance, role: role)
        try after.requireOwned(fragment: definitionURL(instance, role: role))
        guard after.unitFileState == "enabled" else {
            throw SetupError("Owned boot enablement was not established.")
        }
    }

    /// Used for failed/pending configuration: stopped must persist over a subsequent boot.
    /// Disk definition/receipt ownership is checked by SetupEngine before this operation.
    func disable(_ instance: String, role: SetupServiceRole = .server) throws {
        guard roots.platform == .linux else { return }
        let before = try systemdState(instance, role: role)
        try before.requireOwned(fragment: definitionURL(instance, role: role))
        try successful(["disable", "--now", name(instance, role: role)])
        let after = try systemdState(instance, role: role)
        try after.requireOwned(fragment: definitionURL(instance, role: role))
        guard after.unitFileState == "disabled", after.mainPID == 0,
            ["inactive", "failed"].contains(after.activeState)
        else {
            throw SetupError("System service boot startup could not be disabled.")
        }
    }

    /// Encode a literal systemd item. ExecStart expands both specifiers and dollars; Environment
    /// expands specifiers only. No shell is involved, and control characters are rejected.
    static func quoted(_ value: String, executableArgument: Bool = false) throws -> String {
        guard !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw SetupError("System service arguments must not contain control characters.")
        }
        var result = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "%", with: "%%")
        if executableArgument { result = result.replacingOccurrences(of: "$", with: "$$") }
        return "\"" + result + "\""
    }

    func authenticationDefinition(instance: String) throws -> Data {
        let arguments = [
            roots.software.appendingPathComponent("current/bin/tractanda-auth-helper").path,
            "--socket", "/run/tractanda-auth-" + instance + "/auth.sock",
            "--allowed-user", roots.platform.serviceUser,
        ]
        return try systemdDefinition(instance: instance, role: .authentication, arguments: arguments)
    }

    func systemdDefinition(
        instance: String, role: SetupServiceRole, arguments: [String],
        environment: [String: String] = [:]
    ) throws -> Data {
        guard roots.platform == .linux, !instance.isEmpty,
            instance.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0)
                    || (48...57).contains($0) || "-_".utf8.contains($0)
            }),
            let executable = arguments.first, executable.hasPrefix("/"), !executable.contains("%"),
            arguments.count <= 128
        else { throw SetupError("Invalid system service definition.") }
        let runtime = roots.runtime.appendingPathComponent(instance)
        let service = role == .authentication ? "root" : roots.platform.serviceUser
        var lines = [
            "[Unit]", "Description=Tractanda " + role.rawValue + " (" + instance + ")",
            "After=network.target", "", "[Service]", "Type=exec", "User=" + service, "UMask=0077",
            "ExecStart="
                + (try arguments.map { try Self.quoted($0, executableArgument: true) }.joined(separator: " ")),
            "Restart=on-failure", "RestartSec=5s", "TimeoutStartSec=infinity", "TimeoutStopSec=45s",
            "KillMode=control-group",
            "ExecStartPre=+"
                + (try Self.quoted(
                    roots.software.appendingPathComponent("current/bin/tractanda-setup").path,
                    executableArgument: true))
                + " --package-runtime-guard " + instance,
        ]
        if role == .server {
            // RuntimeDirectory is relative to /run. Explicit roots let fixtures avoid host paths;
            // systemd boot recreation is supported only for the approved application-scoped root.
            guard roots.runtime.path == "/run/tractanda" || allowFixtureRuntimeRoot else {
                throw SetupError("Linux system units require the approved /run/tractanda runtime root.")
            }
            lines += [
                "RuntimeDirectory=tractanda/" + instance, "RuntimeDirectoryMode=0711",
                "RuntimeDirectoryPreserve=no",
            ]
            guard runtime.path == "/run/tractanda/" + instance || allowFixtureRuntimeRoot else {
                throw SetupError("Invalid runtime directory.")
            }
        }
        if role == .authentication {
            lines += [
                "RuntimeDirectory=tractanda-auth-" + instance, "RuntimeDirectoryMode=0755",
                "LimitCORE=0",
            ]
        }
        for key in environment.keys.sorted() {
            guard !key.isEmpty,
                key.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 95 }),
                key.first?.isNumber != true
            else { throw SetupError("Invalid system service environment name.") }
            lines.append("Environment=" + (try Self.quoted(key + "=" + environment[key]!)))
        }
        lines += [
            "StandardOutput=journal", "StandardError=journal", "", "[Install]", "WantedBy=multi-user.target",
            "",
        ]
        return Data(lines.joined(separator: "\n").utf8)
    }
}
