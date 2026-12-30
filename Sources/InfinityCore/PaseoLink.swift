import Foundation
import CoreFoundation

/// Paseo status link (off by default). Reads the local Paseo CLI and turns each agent into a status-only
/// observation through the same IngestGate as hooks. Never reads conversations.
///
/// Evidence (installed Paseo 0.20.2 CLI code, read-only; docs/development/WORKLOG.md increment 66):
/// - `paseo ls -g --background --json` → JSON array of rows {id, provider:"<provider>/<model>", status, cwd ("~"-abbreviated),
///   updatedAt, archivedAt, background, labels, workspaceId, ...}. No native provider session id, no pending permissions.
/// - `paseo permit ls --json` → JSON array of {id, agentId, agentShortId, name, description} across agents.
/// - Connection failures print a hint ("paseo daemon start") and exit non-zero; the CLI does not start the daemon.
/// Running these against the user's real Paseo has NOT been observed yet (L3 = 0).
public enum PaseoLink {
    public static let placeholderPrefix = "paseo-"

    /// Whether a row's live status must be shown as "확인 불가". Rows known only from the Paseo listing
    /// (placeholders) are unconfirmed whenever the link is off or failing; rows that also receive hooks only
    /// when the link is on but failing. Finished or unknown rows are not affected.
    public static func unconfirmed(_ s: SessionInfo, linkEnabled: Bool, linkStale: Bool) -> Bool {
        guard s.viaPaseo, [.running, .toolExecuting, .waitingApproval, .waitingInput, .idle].contains(s.status) else { return false }
        if s.sessionId.hasPrefix(placeholderPrefix) { return !linkEnabled || linkStale }
        return linkEnabled && linkStale
    }
    public static let listArguments = ["ls", "-g", "--background", "--json"]
    public static let permitArguments = ["permit", "ls", "--json"]

    public struct Setting: Codable, Equatable, Sendable {
        public var enabled: Bool
        public init(enabled: Bool = false) { self.enabled = enabled }

        public static func load(from support: URL) -> Self {
            let url = support.appendingPathComponent("paseo-link.json")
            return (try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url))) ?? Self()
        }
        public func save(to support: URL) throws {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try AtomicFile.write(try JSONEncoder().encode(self), to: support.appendingPathComponent("paseo-link.json"),
                                 permissions: 0o600)
        }
    }

    public enum PollError: Error, Equatable { case cliMissing, timeout, exit(Int32), unreadable }

    public struct Result: Sendable {
        public var events: [CommonEvent] = []
        /// Paseo agent ids present in this successful listing (used to detect agents that disappeared).
        public var present: Set<String> = []
        public var drops: [DropReason: Int] = [:]
    }

    /// The CLI prints a bare array. Objects wrapping an `agents`/`items`/`data` array are tolerated; nothing else.
    public static func agents(from data: Data) throws -> [[String: Any]] {
        let root = try JSONSerialization.jsonObject(with: data)
        if let list = root as? [[String: Any]] { return list }
        if let list = root as? [Any], list.isEmpty { return [] }
        if let object = root as? [String: Any] {
            for key in ["agents", "items", "data"] {
                if let list = object[key] as? [[String: Any]] { return list }
            }
        }
        throw PollError.unreadable
    }

    static func expandHome(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }

    /// Builds one snapshot per listed agent (provider, absolute cwd, status, pending permissions) and passes it
    /// through the normal gate (policy, project, session allow/deny, identifier checks). Only ids and counts are
    /// taken from permission rows; tool names and descriptions are never kept.
    public static func evaluate(list: Data, permits: Data?, policy: Policy?, mock: Bool, now: Date = Date(),
                                home: String = FileManager.default.homeDirectoryForCurrentUser.path) throws -> Result {
        var pending = Set<String>()
        if let permits {
            for row in try agents(from: permits) {
                if let agent = row["agentId"] as? String { pending.insert(agent) }
            }
        }
        var result = Result()
        let gate = IngestGate(policy: policy)
        for row in try agents(from: list) {
            guard let id = row["id"] as? String, CommonEvent.safeIdentifier(id) else { result.drops[.unidentified, default: 0] += 1; continue }
            // Archived agents are not "present": a previously active row becomes unknown.
            if row["archivedAt"] is String { continue }
            result.present.insert(id)
            // A listing reports the state at the time it was taken. `updatedAt` is when the agent last changed,
            // so it is not used: the observation time (`now`) drives ordering and "마지막 확인".
            var snapshot: [String: Any] = ["id": id]
            for key in ["provider", "status"] { snapshot[key] = row[key] }
            if let cwd = row["cwd"] as? String { snapshot["cwd"] = expandHome(cwd, home: home) }
            // 승인 도구명과 설명은 전달하지 않고, 대기 유무만 유지한다.
            if let attention = row["requiresAttention"] as? NSNumber,
               CFGetTypeID(attention) == CFBooleanGetTypeID() { snapshot["requiresAttention"] = attention.boolValue }
            if pending.contains(id) || (row["pendingPermissions"] as? [Any])?.isEmpty == false {
                snapshot["pendingPermissions"] = [true]
            }
            let wire = try JSONSerialization.data(withJSONObject: snapshot)
            switch gate.evaluate(agent: .paseo, stdin: wire, now: now) {
            case .success(var event):
                if mock {
                    event.origin = .devMock
                    event.sourceName = "개발용 예시(MOCK) · " + event.sourceName
                }
                result.events.append(event)
            case .failure(let reason): result.drops[reason, default: 0] += 1
            }
        }
        return result
    }

    /// `INOTCH_PASEO_CLI` overrides the location (development examples use a fake CLI under build/).
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let override = environment["INOTCH_PASEO_CLI"] { return URL(fileURLWithPath: override) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/Applications/Paseo.app/Contents/Resources/bin/paseo", home + "/.local/bin/paseo"]
            .map(URL.init(fileURLWithPath:)).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Runs the CLI with a hard timeout. Output is capped at 2 MB; stderr is discarded.
    public static func run(cli: URL, arguments: [String], timeout: TimeInterval = 8) throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { throw PollError.cliMissing }
        let process = Process()
        process.executableURL = cli
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        let box = DataBox()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue(label: "paseo-link.read").async {
            while let chunk = try? out.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty { box.append(chunk) }
            drained.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            if done.wait(timeout: .now() + 1) != .success { kill(process.processIdentifier, SIGKILL) }
            // A grandchild may still hold the write end: closing our end ends the reader instead of leaking it.
            try? out.fileHandleForReading.close()
            throw PollError.timeout
        }
        _ = drained.wait(timeout: .now() + 1)
        guard process.terminationStatus == 0 else { throw PollError.exit(process.terminationStatus) }
        return box.data
    }

    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        func append(_ chunk: Data) { lock.lock(); if storage.count < 2_000_000 { storage.append(chunk) }; lock.unlock() }
        var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
    }
}

public extension Store {
    /// Agents that disappeared from a successful Paseo listing: an active status becomes `unknown`.
    /// The last-seen time is not advanced, so the row keeps showing when it was really last observed.
    @discardableResult
    func markAbsentPaseoAgents(present: Set<String>, origin: EventOrigin, now: Date = Date(),
                               observations: [CommonEvent]? = nil) throws -> Int {
        // A reused ID in another project or provider does not keep the old listing alive.
        let keys = observations?.compactMap { event -> String? in
            guard let id = event.providerKeys["paseo_id"], present.contains(id) else { return nil }
            return event.projectId + ":" + event.agentType.rawValue + ":" + id
        } ?? Array(present)
        let column = observations == nil ? "k.paseo_id" : "s.project_id || ':' || s.agent_type || ':' || k.paseo_id"
        return try locked {
            let ts = ISOTime.string(now)
            let rows = try db.query("""
                SELECT DISTINCT s.session_key FROM sessions s JOIN paseo_links l ON l.session_key=s.session_key
                WHERE l.origin=? AND s.status IN ('running','tool_executing','waiting_approval','waiting_input','idle')
                AND NOT EXISTS (SELECT 1 FROM paseo_links k WHERE k.session_key=s.session_key AND k.origin=? AND (\(column)) IN (SELECT value FROM json_each(?)))
                """, [.text(origin.rawValue), .text(origin.rawValue),
                      .text(String(decoding: try JSONEncoder().encode(keys.sorted()), as: UTF8.self))])
            var changed = 0
            for row in rows {
                guard let key = row.str("session_key") else { continue }
                changed += try db.run("UPDATE sessions SET status='unknown', status_ts=? WHERE session_key=? AND (status_ts IS NULL OR status_ts<=?)",
                                      [.text(ts), .text(key), .text(ts)])
            }
            return changed
        }
    }
}

/// A prompt that Paseo delivered for another agent. Paseo appends one self-closing tag to the text: kind
/// "agent-message" when an agent sent the prompt, "agent-notification" when it reports that a child agent finished
/// or waits for a permission. The agent's hook sees both as an ordinary user prompt, but the person did not type them.
/// (Observed with Paseo 0.22.4 on 2026-12-29; a prompt typed in Paseo's own input carries no tag.)
public struct PaseoEnvelope: Equatable, Sendable {
    public enum Kind: String, Sendable { case message = "agent-message", notification = "agent-notification" }
    public let kind: Kind
    /// The sending Paseo agent, when the tag names one.
    public let sourceAgentId: String?
    /// The prompt without the tag.
    public let body: String

    static let tag = try! NSRegularExpression(pattern:
        #"\s*<paseo-message\s+kind="(agent-message|agent-notification)"([^<>]*)/>\s*\z"#)
    static let source = try! NSRegularExpression(pattern: #"\ssource-agent-id="([0-9A-Za-z_-]{1,160})""#)

    /// Only a tag at the very end counts: that is where Paseo puts it, and text that merely quotes one stays the
    /// person's own. Finding a tag can only lower how much the text is trusted, never raise it.
    public init?(prompt: String) {
        let ns = prompt as NSString
        guard let match = Self.tag.firstMatch(in: prompt, range: NSRange(location: 0, length: ns.length)),
              let kind = Kind(rawValue: ns.substring(with: match.range(at: 1))) else { return nil }
        let attributes = ns.substring(with: match.range(at: 2)) as NSString
        self.kind = kind
        sourceAgentId = Self.source.firstMatch(in: attributes as String, range: NSRange(location: 0, length: attributes.length))
            .map { attributes.substring(with: $0.range(at: 1)) }
        body = ns.substring(to: match.range.location)
    }
}
