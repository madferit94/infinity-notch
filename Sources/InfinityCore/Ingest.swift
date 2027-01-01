import CoreFoundation
import Foundation

/// Collection policy written only by the app (or `inotch pause`), read by the hook helper
/// BEFORE any disk write (SECURITY_PRIVACY §2.1).
public struct Policy: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public enum SessionMode: String, Codable, Sendable { case allSessions = "all_sessions", listedSessions = "listed_sessions" }
    public enum TextMode: String, Codable, Sendable { case scanned, metadataOnly = "metadata_only" }

    public struct Project: Codable, Equatable, Sendable {
        public var root: String
        public var mode: SessionMode
        public var allowedSessions: [String]?
        public var excluded: Bool? { didSet { if excluded == true { paseoHandoffAllowed = nil } } }
        public var terminalReadAllowed: Bool? { didSet { if terminalReadAllowed != true { paseoHandoffAllowed = nil } } }
        public var textMode: TextMode { didSet { if textMode != .scanned { paseoHandoffAllowed = nil } } }
        /// A separate, explicit permission. Reading the brain never authorizes launching a model.
        public var paseoHandoffAllowed: Bool?
        public var canEnablePaseoHandoff: Bool {
            terminalReadAllowed == true && textMode == .scanned && wikiEnabled && excluded != true
        }
        /// `false`: status view only. No event bodies, ledger rows, snaps or wiki pages for this project.
        public var wiki: Bool? { didSet { if wiki == false { paseoHandoffAllowed = nil } } }
        public var wikiEnabled: Bool { wiki != false }
        /// `true`: a session is snapped by itself a quiet moment after its agent stops a turn or ends. Off by default.
        public var autoSnap: Bool?
        /// A restriction on the existing quiet-turn trigger, never permission to save by itself.
        public var highContextOnly: Bool?
        public var autoSnapEnabled: Bool { autoSnap == true && wikiEnabled && excluded != true }
        public func allowsQuietSnap(percent: Double?) -> Bool {
            guard autoSnapEnabled else { return false }
            guard highContextOnly == true else { return true }
            guard let percent else { return false }
            return (90...100).contains(percent)
        }
        public init(root: String, mode: SessionMode = .allSessions, textMode: TextMode = .scanned) {
            self.root = root; self.mode = mode; self.textMode = textMode
        }
    }

    public var policyVersion: Int = Policy.currentVersion
    public var paused: Bool = false
    public var projects: [Project] = []
    public var sessionsAllow: [String] = []
    public var sessionsDeny: [String] = []

    public init(paused: Bool = false, projects: [Project] = [], sessionsAllow: [String] = [], sessionsDeny: [String] = []) {
        self.paused = paused; self.projects = projects; self.sessionsAllow = sessionsAllow; self.sessionsDeny = sessionsDeny
    }

    public enum LoadError: Error, Equatable { case missing, unreadable, badPermissions, wrongOwner, unknownVersion, invalid }

    /// Loads and validates the policy file (owner == current uid, mode no broader than 0600).
    public static func load(from url: URL) -> Result<Policy, LoadError> {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return .failure(errno == ENOENT ? .missing : .unreadable) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return .failure(.unreadable) }
        guard st.st_uid == getuid() else { return .failure(.wrongOwner) }
        guard st.st_mode & 0o177 == 0 else { return .failure(.badPermissions) }
        guard let data = try? handle.readToEnd() else { return .failure(.unreadable) }
        guard let p = try? JSONDecoder().decode(Policy.self, from: data) else { return .failure(.invalid) }
        guard p.policyVersion == currentVersion else { return .failure(.unknownVersion) }
        return .success(p)
    }

    /// Atomic write with 0600 permissions.
    public func save(to url: URL) throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try AtomicFile.write(try enc.encode(self), to: url, permissions: 0o600)
    }

    public static func current(at url: URL) throws -> Self {
        switch load(from: url) {
        case .success(let policy): return policy
        case .failure(.missing): return Policy()
        case .failure(let error): throw error
        }
    }

    @discardableResult
    public static func update(at url: URL, _ edit: (inout Self) throws -> Void) throws -> Self {
        try withLockedPolicy(at: url) { current in
            var policy = current
            try edit(&policy)
            try policy.save(to: url)
            return policy
        }
    }

    static func withLockedPolicy<T>(at url: URL, _ work: (Policy) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        return try work(current(at: url))
    }

    /// Whether a stored session may still be shown (notch list, status view). Same rules as collection,
    /// except `paused` (pausing stops new collection but keeps the current view).
    public func showsSession(agent: AgentType, sessionId: String, projectRoot: String) -> Bool {
        guard let project = project(containing: projectRoot), project.excluded != true else { return false }
        let key = "\(agent.rawValue):\(sessionId)"
        if sessionsDeny.contains(key) { return false }
        if project.mode == .listedSessions && !(project.allowedSessions ?? sessionsAllow).contains(key) { return false }
        return true
    }

    /// Compare the fields used by showsSession. Toggling auto snap does not invalidate readings.
    public func hasSameMeterScope(as other: Self) -> Bool {
        guard paused == other.paused, sessionsAllow == other.sessionsAllow, sessionsDeny == other.sessionsDeny,
              projects.count == other.projects.count else { return false }
        return zip(projects, other.projects).allSatisfy { a, b in
            a.root == b.root && a.mode == b.mode && a.allowedSessions == b.allowedSessions && a.excluded == b.excluded
        }
    }

    /// Notch list filter. Without a readable policy nothing is shown (fail closed): revoked sessions and their
    /// last request text must not reappear because the policy file is damaged or has wrong permissions.
    public static func visibleSessions(_ sessions: [SessionInfo], policy: Policy?) -> [SessionInfo] {
        guard let policy else { return [] }
        return sessions.compactMap { stored in
            guard policy.showsSession(agent: stored.agentType, sessionId: stored.sessionId, projectRoot: stored.projectRoot)
            else { return nil }
            var row = stored
            if !policy.allowsPanelText(agent: row.agentType, sessionId: row.sessionId, root: row.projectRoot) {
                row.lastPrompt = nil
            }
            return row
        }
    }

    /// 이미 수신한 본문도 현재 프로젝트와 세션의 허용 범위 안에서만 다시 보여 준다.
    public func allowsPanelText(agent: AgentType, sessionId: String, root: String) -> Bool {
        guard let scope = project(containing: root), scope.root == root,
              scope.wikiEnabled, scope.textMode == .scanned else { return false }
        return showsSession(agent: agent, sessionId: sessionId, projectRoot: root)
    }

    public enum ProjectError: Error, Equatable { case notADirectory, tooBroad }

    /// Validates a folder for collection: an existing absolute directory that is neither the home folder nor one
    /// of its ancestors (allowing those would collect every project below them). Returns the resolved path.
    public static func projectRoot(_ path: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) throws -> String {
        let root = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
            throw ProjectError.notADirectory
        }
        let realHome = URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath().path
        guard root != "/", root != realHome, !realHome.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { throw ProjectError.tooBroad }
        return root
    }

    /// Allows a folder. One that is already listed keeps its settings: the options only narrow collection, so
    /// repeating the command cannot turn metadata-only back into text or lift an exclusion.
    /// A new line inside a folder that is already listed starts no wider than that folder, for the same reason:
    /// this is what the terminal calls, any program the person runs can call it, and widening is done in the app.
    @discardableResult
    public mutating func allow(root: String, metadataOnly: Bool = false, wikiOff: Bool = false) -> Project {
        var project = projects.first { $0.root == root } ?? {
            var new = Project(root: root)
            if let outer = enclosing(root) {
                new.textMode = outer.textMode
                new.mode = outer.mode
                new.allowedSessions = outer.allowedSessions
                if outer.wiki == false { new.wiki = false }
                if outer.excluded == true { new.excluded = true }
            }
            return new
        }()
        if metadataOnly { project.textMode = .metadataOnly }
        if wikiOff { project.wiki = false }
        if let i = projects.firstIndex(where: { $0.root == root }) { projects[i] = project } else { projects.append(project) }
        return project
    }

    public enum Revocation: Equatable {
        case notListed, removed
        /// The folder lies inside this listed folder, so its line stays, marked excluded.
        case keptExcluded(inside: String)
    }

    /// Takes a folder out of collection. It may no longer exist, so the path is compared with the list, not the disk.
    /// A folder inside another listed folder keeps its line, marked excluded: without a line of its own it would
    /// fall to the outer folder's settings, and taking a folder out must never widen what is collected from it.
    @discardableResult
    public mutating func revoke(path: String) -> Revocation {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let names: Set<String> = [path, url.path, url.resolvingSymlinksInPath().path,
            url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path]
        var outcome = Revocation.notListed
        for i in projects.indices.reversed() where names.contains(projects[i].root) {
            if let outer = enclosing(projects[i].root) {
                projects[i].excluded = true
                outcome = .keptExcluded(inside: outer.root)
            } else {
                projects.remove(at: i)
                if outcome == .notListed { outcome = .removed }
            }
        }
        return outcome
    }

    /// The listed folder this folder lies strictly inside (the innermost one), if any.
    public func enclosing(_ root: String) -> Project? {
        projects.filter { root != $0.root && root.hasPrefix($0.root.hasSuffix("/") ? $0.root : $0.root + "/") }
            .max { $0.root.count < $1.root.count }
    }

    public func project(containing root: String) -> Project? {
        projects.filter { root == $0.root || root.hasPrefix($0.root.hasSuffix("/") ? $0.root : $0.root + "/") }
            .max { $0.root.count < $1.root.count }
    }
}

public enum DropReason: String, Error, Sendable, CaseIterable {
    case ignoredObservation = "ignored_observation"
    case noPolicy = "no_policy", paused, projectNotAllowed = "project_not_allowed",
         sessionNotAllowed = "session_not_allowed", parseError = "parse_error",
         unidentified, oversize, unknownEvent = "unknown_event", internalError = "internal_error",
         spoolFull = "spool_full"
}

/// Turns raw official-hook stdin into a whitelisted, redacted CommonEvent, or a drop reason.
/// Nothing is written to disk by this type. (SECURITY_PRIVACY §2.2)
public struct IngestGate {
    public static let maxInputBytes = 1_000_000
    public static let maxTextBytes = 8_192

    public let policy: Policy?
    public init(policy: Policy?) { self.policy = policy }

    /// JSON booleans also bridge to NSNumber. Missing, ambiguous or nonnumeric codes stay unknown.
    private static func exitCode(in response: [String: Any]) -> Int? {
        var code: Int?
        for key in ["exit_code", "exitCode"] {
            guard let value = response[key] else { continue }
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let integer = value as? Int, code == nil || code == integer else { return nil }
            code = integer
        }
        return code
    }

    /// Claude Code's Bash result carries no exit code (docs: `stdout`, `stderr`, `interrupted`, `isImage`).
    /// A command that exits non-zero fires PostToolUseFailure whose `error` starts with `Exit code N`,
    /// so a foreground, uninterrupted PostToolUse means the command exited 0. The exception is a command whose
    /// non-zero code is not an error (grep without a match, diff with differences): Claude Code 2.1.347 has a
    /// `returnCodeInterpretation` result field for those (seen in its binary, not in the docs), so they stay unknown.
    /// Background launches, interruptions and failures without that first line stay unknown.
    static func claudeBashExitCode(type: EventType, fields: [String: Any], input: [String: Any]) -> Int? {
        func flag(_ value: Any?) -> Bool? {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        switch type {
        case .toolCompleted:
            guard flag(input["run_in_background"]) != true,
                  let response = fields["tool_response"] as? [String: Any],
                  flag(response["interrupted"]) == false,
                  response["backgroundTaskId"] == nil,
                  response["returnCodeInterpretation"].map({ $0 is NSNull }) ?? true else { return nil }
            return 0
        case .toolFailed:
            guard flag(fields["is_interrupt"]) != true, let error = fields["error"] as? String,
                  let first = error.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first,
                  first.hasPrefix("Exit code "), let code = Int(first.dropFirst("Exit code ".count)) else { return nil }
            return code
        default: return nil
        }
    }

    /// Codex sends the model-facing text of a shell call as `tool_response` (docs: "Other local function tools
    /// normally send their model-facing output"). Its header comes before an `Output:` line (codex-cli 0.166.0 binary, L2):
    ///   shell:        Exit code: N / Wall time: S seconds / [Total output lines: N] / Output:
    ///   unified exec: Chunk ID: X / Wall time: S seconds / Process exited with code N / Original token count: N / Output:
    /// Only a header made entirely of those lines counts. A running process or any other text stays unknown.
    static func codexShellExitCode(_ response: Any?) -> Int? {
        guard let text = response as? String else { return nil }
        var code: Int?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(8) {
            if line == "Output:" { return code }
            func number(after prefix: String) -> Int? {
                line.hasPrefix(prefix) ? Int(line.dropFirst(prefix.count)) : nil
            }
            if let n = number(after: "Exit code: ") ?? number(after: "Process exited with code ") {
                guard code == nil else { return nil }
                code = n
            } else if line.hasPrefix("Wall time: ") && line.hasSuffix(" seconds") {
                guard Double(line.dropFirst("Wall time: ".count).dropLast(" seconds".count)) != nil else { return nil }
            } else if number(after: "Total output lines: ") != nil || number(after: "Original token count: ") != nil {
                continue
            } else if line.hasPrefix("Chunk ID: ") && line.count < 64 {
                continue
            } else {
                return nil
            }
        }
        return nil
    }

    /// `paseoAgentId`: the helper's own PASEO_AGENT_ID (set by Paseo for the agents it runs and inherited by hooks).
    /// It links a native session to its Paseo agent so both paths count as one row.
    public func evaluate(agent transport: AgentType, stdin data: Data, now: Date = Date(),
                         paseoAgentId: String? = nil) -> Result<CommonEvent, DropReason> {
        guard data.count <= Self.maxInputBytes else { return .failure(.oversize) }
        guard let policy else { return .failure(.noPolicy) }
        guard let wire = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .failure(.parseError) }
        if policy.paused { return .failure(.paused) }
        let input: ProviderInput
        do { input = try ProviderInput.decode(agent: transport, json: wire) }
        catch let reason as DropReason { return .failure(reason) }
        catch { return .failure(.parseError) }
        let obj = input.fields, agent = input.agent
        var type = input.type
        guard let sessionId = obj["session_id"] as? String, CommonEvent.safeIdentifier(sessionId),
              let cwd = obj["cwd"] as? String, cwd.hasPrefix("/"), !cwd.contains("\0") else { return .failure(.unidentified) }
        // An id that looks like a secret is not stored. A row from the Paseo listing is named "paseo-" plus the
        // Paseo agent id, which ProviderInput already checked on its own; with the prefix a plain UUID grows to 42
        // characters and the long-string rule took every real row for a secret (tests used short ids).
        let named = transport == .paseo && sessionId.hasPrefix(PaseoLink.placeholderPrefix)
            ? String(sessionId.dropFirst(PaseoLink.placeholderPrefix.count)) : sessionId
        guard SecretScanner.redact(named).count == 0 else { return .failure(.unidentified) }
        let root = URL(fileURLWithPath: cwd).standardizedFileURL.resolvingSymlinksInPath().path
        guard let project = policy.project(containing: root), project.excluded != true else { return .failure(.projectNotAllowed) }
        for path in input.workspaces {
            guard path.hasPrefix("/"), !path.contains("\0"),
                  policy.project(containing: URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path) == project
            else { return .failure(.projectNotAllowed) }
        }
        let sessionKey = "\(agent.rawValue):\(sessionId)"
        if policy.sessionsDeny.contains(sessionKey) { return .failure(.sessionNotAllowed) }
        if project.mode == .listedSessions && !(project.allowedSessions ?? policy.sessionsAllow).contains(sessionKey) { return .failure(.sessionNotAllowed) }

        // Build a NEW object from whitelisted fields only. Unknown fields are never copied.
        var payload: [String: String] = [:]
        var keys: [String: String] = [:]
        var redactions = 0
        let scanned = project.textMode == .scanned
        func text(_ key: String, _ value: Any?) {
            guard let s = value as? String else { return }
            payload[key + "_length"] = String(s.utf8.count)
            guard scanned else { return }
            let r = SecretScanner.redact(s)
            redactions += r.count
            payload[key] = SecretScanner.truncate(r.text, maxBytes: Self.maxTextBytes)
        }
        for k in ["turn_id", "tool_use_id", "prompt_id", "agent_id"] {
            if let v = obj[k] as? String { keys[k] = v }
        }
        if type == .orchestratorLinked || type == .statusObserved { keys["paseo_id"] = obj["paseo_id"] as? String }
        else if let id = paseoAgentId, CommonEvent.safeIdentifier(id), SecretScanner.redact(id).count == 0 { keys["paseo_id"] = id }
        // Wiki storage off: keep only the observable status. Bodies, commands and markers are never built.
        var observed = (obj["observed_status"] as? String).flatMap(SessionStatus.init(rawValue:))
        if !project.wikiEnabled && type != .orchestratorLinked && type != .statusObserved {
            guard let status = SessionStatus.derived(from: type) else { return .failure(.ignoredObservation) }
            type = .statusObserved
            observed = status
            keys = keys.filter { $0.key == "agent_id" || $0.key == "paseo_id" }
        }
        if type == .statusObserved {
            guard let observed else { return .failure(.unidentified) }
            let at = (obj["observed_at"] as? String).flatMap { ISOTime.date($0) ?? ISO8601DateFormatter().date(from: $0) }
            let when = at.map { min($0, now) } ?? now
            let agentId = keys["agent_id"].flatMap { CommonEvent.safeIdentifier($0) ? "\(agent.rawValue):\(sessionId)/\($0)" : nil }
            return .success(CommonEvent(agentType: agent, sessionId: sessionId, agentId: agentId,
                                        projectId: ProjectIdentity.projectId(root: project.root), projectRoot: project.root,
                                        eventType: .statusObserved, timestamp: when,
                                        origin: transport == .paseo ? .paseoSnapshot : .hook,
                                        sourceName: "\(transport.rawValue).\(input.name)",
                                        providerKeys: keys.filter { $0.key == "paseo_id" && CommonEvent.safeIdentifier($0.value) },
                                        payload: ["observed_status": observed.rawValue]))
        }
        var verification: VerificationStatus = .observed
        switch type {
        case .sessionStarted:
            if let s = obj["source"] as? String { payload["start_source"] = s }
            if let m = obj["model"] as? String { payload["model"] = m }
            if let pm = obj["permission_mode"] as? String { payload["permission_mode"] = pm }
        case .promptSubmitted:
            let prompt = obj["prompt"] ?? obj["user_prompt"]
            if let envelope = (prompt as? String).flatMap(PaseoEnvelope.init(prompt:)) {
                // Another agent wrote this text. It is kept as that agent's claim: markers in it decide nothing.
                text("text", envelope.body)
                verification = .agentClaim
                keys["paseo_message"] = envelope.kind.rawValue
                if let from = envelope.sourceAgentId { keys["paseo_from"] = from }
            } else {
                text("text", prompt)
                verification = .userStated
            }
        case .toolStarted, .toolCompleted, .toolFailed:
            let toolName = obj["tool_name"] as? String ?? "unknown"
            payload["tool_name"] = toolName
            let input = obj["tool_input"] as? [String: Any] ?? [:]
            if EditCapture.tools.contains(toolName), let patch = input["command"] as? String {
                let paths = EditCapture.paths(in: patch)
                if !paths.isEmpty { payload["files"] = paths.joined(separator: "\n") }
            } else if scanned, let cmd = input["command"] as? String,
                      (agent != .codex || ["Bash", "exec_command", "shell", "shell_command"].contains(toolName)),
                      !EditCapture.excludesCommand(tool: toolName, command: cmd) {
                if SecretScanner.isSensitiveCommand(cmd) {
                    payload["command"] = "«REDACTED:sensitive_command»"; redactions += 1
                } else { text("command", cmd) }
            }
            if payload["files"] == nil, let fp = input["file_path"] as? String,
               fp.rangeOfCharacter(from: .controlCharacters) == nil {
                payload["files"] = SecretScanner.isSensitivePath(fp) ? "«sensitive_path»" : fp
            }
            // tool_response bodies are never stored; only a documented-looking exit code if present.
            if let response = obj["tool_response"] as? [String: Any], let code = Self.exitCode(in: response) {
                payload["exit_code"] = String(code)
            } else if agent == .claude, toolName == "Bash",
                      let code = Self.claudeBashExitCode(type: type, fields: obj, input: input) {
                payload["exit_code"] = String(code)
            } else if agent == .codex, type == .toolCompleted,
                      ["Bash", "exec_command", "shell", "shell_command"].contains(toolName),
                      let code = Self.codexShellExitCode(obj["tool_response"]) {
                payload["exit_code"] = String(code)
            }
        case .turnStopped:
            text("last_assistant_message", obj["last_assistant_message"])
            verification = .agentClaim
        case .approvalRequested:
            payload["tool_name"] = obj["tool_name"] as? String ?? "unknown"
        case .subagentStarted, .subagentStopped:
            if let t = obj["agent_type"] as? String { payload["agent_type"] = t }
        default: break
        }
        for key in Array(keys.keys) {
            if let value = keys[key], !CommonEvent.safeIdentifier(value) || SecretScanner.redact(value).count > 0 { keys.removeValue(forKey: key) }
        }
        for (key, value) in payload {
            let r = SecretScanner.redact(value)
            payload[key] = SecretScanner.truncate(r.text, maxBytes: Self.maxTextBytes)
            redactions += r.count
        }
        let agentId = keys["agent_id"].map { "\(agent.rawValue):\(sessionId)/\($0)" }
        return .success(CommonEvent(agentType: agent, sessionId: sessionId, agentId: agentId,
                                    projectId: ProjectIdentity.projectId(root: project.root), projectRoot: project.root,
                                    eventType: type, timestamp: now, origin: transport == .paseo ? .paseoSnapshot : .hook,
                                    sourceName: "\(transport.rawValue).\(input.name)", providerKeys: keys,
                                    payload: payload, verification: verification, redactionCount: redactions))
    }
}

/// Spool: one atomically-written file per event (DECISIONS D04). Only sanitized events reach here.
public struct Spool {
    /// Upper bound of waiting files. Hooks keep writing while the app is closed; without a bound the folder grows
    /// without limit. When full, new events are dropped (reason `spool_full`); nothing already waiting is deleted.
    public static let maxPending = 5_000
    public struct Full: Error {}

    public let dir: URL
    public var limit: Int
    public init(dir: URL, limit: Int = Spool.maxPending) { self.dir = dir; self.limit = limit }

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer(); try value.encode(ISOTime.string(date))
        }; e.outputFormatting = [.sortedKeys]; return e
    }()
    public static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .custom { decoder in
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let date = ISOTime.date(s) ?? ISO8601DateFormatter().date(from: s) else { throw CocoaError(.coderReadCorrupt) }; return date
    }; return d }()

    public func write(_ event: CommonEvent) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let waiting = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.count ?? 0
        guard waiting < limit else { throw Full() }
        let name = "\(Int64(event.timestamp.timeIntervalSince1970 * 1_000_000))-\(event.deliveryId).json"
        let url = dir.appendingPathComponent(name)
        try AtomicFile.write(try Self.encoder.encode(EditCapture.sanitized(event)), to: url, permissions: 0o600)
        return url
    }

    public func pending() -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Whether an observation has just arrived and is about to be taken in. A file that
    /// cannot be read stays in the folder on purpose; it is old, and must not hold up saving forever.
    public func arriving(now: Date = Date(), within seconds: TimeInterval = 10) -> Bool {
        pending().contains { url in
            guard let written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            else { return false }
            // A date in the future is a wrong clock, not a new arrival.
            return (0..<seconds).contains(now.timeIntervalSince(written))
        }
    }

    public func read(_ url: URL) throws -> CommonEvent {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_size <= IngestGate.maxInputBytes,
              let data = try handle.read(upToCount: IngestGate.maxInputBytes + 1), data.count <= IngestGate.maxInputBytes
        else { throw CocoaError(.fileReadCorruptFile) }
        var e = try EditCapture.sanitized(Self.decoder.decode(CommonEvent.self, from: data))
        guard CommonEvent.safeIdentifier(e.sessionId), CommonEvent.safeIdentifier(e.deliveryId) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Second pass at the spool-to-database boundary; unknown payload keys are discarded.
        let allowed: Set<String> = ["start_source", "model", "permission_mode", "text", "text_length", "tool_name",
                                    "command", "command_length", "files", "exit_code", "last_assistant_message",
                                    "last_assistant_message_length", "agent_type", "observed_status"]
        e.payload = e.payload.filter { allowed.contains($0.key) }
        if e.eventType == .statusObserved {
            // Status rows carry exactly one enumerated value; nothing free-form crosses this boundary.
            guard let value = e.payload["observed_status"], SessionStatus(rawValue: value) != nil else { throw CocoaError(.fileReadCorruptFile) }
            e.payload = ["observed_status": value]
            return e
        }
        for (key, value) in e.payload {
            if key == "command" && SecretScanner.isSensitiveCommand(value) {
                e.payload[key] = "«REDACTED:sensitive_command»"; e.redactionCount += 1
            } else if key == "files" && SecretScanner.isSensitivePath(value) {
                e.payload[key] = "«sensitive_path»"; e.redactionCount += 1
            } else {
                let checked = SecretScanner.redact(value)
                e.payload[key] = SecretScanner.truncate(checked.text, maxBytes: IngestGate.maxTextBytes)
                e.redactionCount += checked.count
            }
        }
        return e
    }

    /// Serialize rotation and append across hook processes. No input identifiers or payload.
    public static func logDrop(_ reason: DropReason, agent: AgentType?, logURL: URL, mock: Bool, now: Date = Date()) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let lock = open(logURL.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { return }
        let line = "\(ISOTime.string(now)) \(agent?.rawValue ?? "-") \(reason.rawValue) \(mock ? "mock" : "ingest")\n"
        var info = stat()
        if lstat(logURL.path, &info) == 0, info.st_size + Int64(line.utf8.count) > 1_000_000 {
            guard rename(logURL.path, logURL.appendingPathExtension("1").path) == 0 else { return }
        }
        let fd = open(logURL.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
        try? handle.write(contentsOf: Data(line.utf8))
    }
}

public enum AtomicFile {
    /// tmp (O_EXCL, given permissions) → fsync → rename.
    public static func write(_ data: Data, to url: URL, permissions: Int = 0o644) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(permissions))
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var ok = true
        data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { ok = false; break }
                off += n
            }
        }
        if ok { ok = fsync(fd) == 0 }
        close(fd)
        guard ok else { unlink(tmp.path); throw POSIXError(.EIO) }
        guard rename(tmp.path, url.path) == 0 else {
            let e = errno; unlink(tmp.path); throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO)
        }
    }
}

public extension Spool {
    /// A hook that is stopped between writing its record and renaming it (agents give a hook one second) leaves the
    /// temporary file behind, with the record's text in it. Nothing ever reads such a file, and an erase does not
    /// know whose it is. The app removes the ones no running hook can still be writing.
    @discardableResult
    func sweepAbandoned(olderThan age: TimeInterval = 60, now: Date = Date()) -> Int {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var removed = 0
        for url in items where url.lastPathComponent.hasPrefix(".") && url.pathExtension == "tmp" {
            guard let written = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(written) > age else { continue }
            if unlink(url.path) == 0 { removed += 1 }
        }
        return removed
    }

    /// Leave uncommitted files in place. One unreadable file must not hide unrelated sessions.
    func drain(into store: Store, received: (CommonEvent) -> Void = { _ in }) -> Int {
        sweepAbandoned()
        var failures = 0
        for url in pending() {
            do {
                let event = try read(url)
                if try store.insert(event) { received(event) }
                try FileManager.default.removeItem(at: url)
            } catch { failures += 1 }
        }
        return failures
    }
}
