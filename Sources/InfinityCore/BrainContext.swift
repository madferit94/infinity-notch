import Foundation

/// Immutable decisions and pointers. Original event bodies live only in their own generation.
struct ContextIndex: Codable {
    struct Pointer: Codable {
        let session, generation: String
    }
    let decisions: [DecisionVersion]
    let pointers: [String: Pointer]
    let runLinks: [String: [DeclaredRun]]?

    func allSources(for record: DecisionVersion) -> [String] {
        guard let links = runLinks?[record.versionId] else { return record.sources }
        return record.sources + links.map(\.run)
    }

    init(decisions: [DecisionVersion], events: [StoredEvent], previous: [String: String], generation: String, ordinals: [String: Int64]) throws {
        self.decisions = decisions.sorted { ($0.firstTs, $0.versionId) > ($1.firstTs, $1.versionId) }
        runLinks = DeclaredRun.index(decisions: decisions, events: events, generations: ordinals)
        var cited = Set(decisions.flatMap(\.sources))
        if let runLinks { for links in runLinks.values { cited.formUnion(links.map(\.run)) } }
        pointers = Dictionary(uniqueKeysWithValues: events.compactMap {
            let event = $0.event
            guard cited.contains(event.deliveryId) else { return nil }
            return (event.deliveryId, Pointer(session: event.sessionKey, generation: previous[event.deliveryId] ?? generation))
        })
        guard pointers.count == cited.count else { throw ContextError.integrity }
    }
}

public enum ContextError: String, Error {
    case denied, projectMismatch = "project_mismatch", integrity = "integrity_error"
    case questionMissing = "question_not_found", sourceMissing = "source_not_found", snapshotMissing = "snapshot_not_found", invalid = "invalid_arguments"
}

public struct BrainCitation: Codable, Identifiable {
    public let id, agent, session, sessionKey, timestamp, excerpt, verification, path: String
    public let storedText: String?
    public let line: Int
    public let mock: Bool
}
public struct BrainEntry: Codable, Identifiable {
    public let id, kind, title, reason, state: String
    public let citations: [BrainCitation]
    public var supersededBy: String?
    public var linkedRuns: [DecisionRunEvidence]?
    public var pendingReason: String?
    /// The key the decision or task was stated under (`[결정 storage]` → "storage"). Absent for a candidate found
    /// automatically, whose key is only an internal hash.
    public var topic: String?
    public var isInferredCandidate: Bool { state == "pending" && pendingReason == "semantic_inference" }
    /// A task an agent wrote down and the person has not written themselves.
    public var isAgentWrittenTask: Bool { kind == "todo" && pendingReason == "agent_claim" }
}
public struct ContextResult: Codable {
    public let project, state: String
    public let snapshot: String?
    public let entries: [BrainEntry]
    public static func empty(project: String) -> ContextResult {
        ContextResult(project: project, state: "no_snapshot", snapshot: nil, entries: [])
    }
}

public extension Policy {
    func terminalScope(cwd: String, expected: String) throws -> Project {
        let real = URL(fileURLWithPath: cwd).standardizedFileURL.resolvingSymlinksInPath().path
        guard let scope = project(containing: real), scope.excluded != true, scope.terminalReadAllowed == true else { throw ContextError.denied }
        guard ProjectIdentity.projectId(root: scope.root) == expected else { throw ContextError.projectMismatch }
        return scope
    }

    func permits(session: String, in scope: Project) -> Bool {
        !sessionsDeny.contains(session) && (scope.mode == .allSessions || (scope.allowedSessions ?? sessionsAllow).contains(session))
    }
}

public extension SnapCoordinator {
    internal func verifiedCitation(_ source: SourceRecord, includeText: Bool, batch: SourceReadBatch) throws -> BrainCitation {
        guard let generation = source.generation, let location = try verifiedSource(source, batch: batch) else { throw ContextError.integrity }
        return citation(for: source, in: generation, line: location.line, includeText: includeText)
    }

    private func citation(for source: SourceRecord, in generation: String, line: Int, includeText: Bool) -> BrainCitation {
        let event = source.event
        return BrainCitation(id: source.id, agent: event.agentType.title, session: event.sessionId, sessionKey: event.sessionKey,
            timestamp: ISOTime.string(event.timestamp), excerpt: source.excerpt ?? "", verification: event.verification.rawValue,
            path: "snapshots/" + generation + "/raw/" + event.agentType.rawValue + "/" + event.sessionId + ".jsonl",
            storedText: includeText ? source.storedText : nil, line: line, mock: event.origin == .devMock)
    }

    /// Fix one verified generation for the entire request. A later unverified publication cannot replace it.
    func context(project: Policy.Project, policy: Policy, snapshot: String? = nil, query: String = "",
                 citation: String? = nil, statusOnly: Bool = false) throws -> ContextResult {
        try readContext(project: project, policy: policy, snapshot: snapshot, query: query, citation: citation,
                        statusOnly: statusOnly, focusedVersion: nil)
    }

    func reviewQuestion(project: Policy.Project, policy: Policy, snapshot: String, id: String) throws -> BrainReview {
        if id.hasPrefix(BrainReviewQuestion.Kind.similarDecision.rawValue + "/") {
            // Both records must still be visible and paired in this exact snapshot.
            return try context(project: project, policy: policy, snapshot: snapshot).review.selecting(id)
        }
        let version = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let result = try readContext(project: project, policy: policy, snapshot: snapshot, query: "", citation: nil,
                                     statusOnly: false, focusedVersion: version)
        return try result.review.selecting(id)
    }

    private func readContext(project: Policy.Project, policy: Policy, snapshot: String?, query: String,
                             citation: String?, statusOnly: Bool, focusedVersion: String?) throws -> ContextResult {
        let id = ProjectIdentity.projectId(root: project.root)
        guard project.excluded != true, policy.projects.contains(project) else { throw ContextError.denied }
        let rows = try store.db.query("""
            SELECT snap_id,gen_dir,manifest_sha FROM snapshots WHERE project_id=? AND status='verified'
              AND (? IS NULL OR snap_id=?) ORDER BY rowid DESC LIMIT 1
            """, [.text(id), .opt(snapshot), .opt(snapshot)])
        guard let row = rows.first, let snap = row.str("snap_id"), let gen = row.str("gen_dir") else {
            if snapshot != nil { throw ContextError.snapshotMissing }
            return .empty(project: id)
        }
        guard CommonEvent.safeIdentifier(gen), gen != ".", gen != ".." else { throw ContextError.integrity }
        let dir = brain.resolvingSymlinksInPath().appendingPathComponent("snapshots").appendingPathComponent(gen)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let indexURL = dir.appendingPathComponent("context.json")
        guard [manifestURL,indexURL].allSatisfy({ $0.path == $0.resolvingSymlinksInPath().path }) else { throw ContextError.integrity }
        let manifest = try verifiedManifest(at: manifestURL, row: row, project: id)
        guard let file = manifest.files.first(where: { $0.gen == "context.json" }) else {
            if citation != nil { throw ContextError.sourceMissing }
            return ContextResult(project: id, state: "legacy_snapshot", snapshot: snap, entries: [])
        }
        let bytes = try Data(contentsOf: indexURL)
        guard Hashing.sha256Hex(bytes) == file.sha else { throw ContextError.integrity }
        let index = try JSONDecoder().decode(ContextIndex.self, from: bytes)
        var entries: [BrainEntry] = []
        // Supersession and completion depend on the whole topic. Hide derived state when a contributor is private.
        let privateTopics = Set(index.decisions.filter { record in
            record.sources.isEmpty || !index.allSources(for: record).allSatisfy { source in
                index.pointers[source].map { policy.permits(session: $0.session, in: project) } ?? false
            }
        }.map { [$0.kind, $0.topicKey] })
        if !statusOnly && project.textMode == .scanned {
            let visible = index.decisions.filter { record in
                guard !privateTopics.contains([record.kind, record.topicKey]),
                      citation.map(index.allSources(for: record).contains) ?? true else { return false }
                return query.isEmpty || [record.statement, record.reason ?? "", record.topicKey].contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
            }
            let visibleIDs = Set(visible.map(\.versionId))
            var output = visible
            if let focusedVersion {
                let successor = visible.first { $0.versionId == focusedVersion }?.supersededBy
                output = visible.filter { $0.versionId == focusedVersion || $0.versionId == successor }
            }
            var allIDs: Set<String>
            let requested: Set<String>
            if let citation {
                requested = visible.isEmpty ? [] : [citation]
                allIDs = requested
                // Opening a linked run rechecks the original user declarations that named it.
                for record in visible {
                    for link in index.runLinks?[record.versionId] ?? [] where link.run == citation {
                        allIDs.insert(link.declaration)
                    }
                }
            } else {
                allIDs = Set(visible.flatMap(index.allSources))
                requested = Set(output.flatMap(index.allSources))
            }
            // A focused question still rejects corruption in any other visible record.
            let citations = try readCitations(allIDs, returning: requested, pointers: index.pointers,
                                              project: id, root: project.root, includeText: citation != nil)
            entries = output.map { record in
                let successor = record.supersededBy.flatMap { visibleIDs.contains($0) ? $0 : nil }
                return BrainEntry(id: record.versionId, kind: record.kind, title: record.statement,
                    reason: record.reason ?? "", state: record.status.rawValue,
                    citations: Set(record.sources).sorted().compactMap { citations[$0] },
                    supersededBy: record.status == .superseded ? successor : nil,
                    linkedRuns: index.evidence(for: record.versionId, citations: citations),
                    pendingReason: record.status == .pending || record.kind == "todo" ? record.pendingReason : nil,
                    topic: record.topicKey.hasPrefix("candidate.") ? nil : record.topicKey)
            }
        }
        if citation != nil && entries.isEmpty { throw ContextError.sourceMissing }
        return ContextResult(project: id, state: "verified", snapshot: snap, entries: entries)
    }

    private func readCitations(_ ids: Set<String>, returning requested: Set<String>,
                               pointers: [String: ContextIndex.Pointer], project: String, root: String,
                               includeText: Bool) throws -> [String: BrainCitation] {
        let ordered = ids.sorted {
            let a = pointers[$0], b = pointers[$1]
            return (a?.generation ?? "", a?.session ?? "", $0) < (b?.generation ?? "", b?.session ?? "", $1)
        }
        let batch = SourceReadBatch()
        var citations: [String: BrainCitation] = [:]
        for start in stride(from: 0, to: ordered.count, by: 128) {
            let group = ordered[start..<min(start + 128, ordered.count)]
            let data = try JSONEncoder().encode(Array(group))
            let rows = try store.db.query("""
                SELECT e.delivery_id,e.event_json,s.snap_id,s.manifest_sha,s.gen_dir,
                  (SELECT count(*) FROM events earlier WHERE earlier.session_key=e.session_key
                   AND earlier.seq>r.from_seq AND earlier.seq<=e.seq) AS line
                FROM json_each(?) wanted CROSS JOIN events e ON e.delivery_id=wanted.value
                JOIN snapshot_ranges r ON r.session_key=e.session_key AND e.seq>r.from_seq AND e.seq<=r.to_seq
                JOIN snapshots s ON s.snap_id=r.snap_id AND s.project_id=e.project_id
                WHERE e.project_id=? AND s.status='verified'
                """, [.text(String(decoding: data, as: UTF8.self)), .text(project)])
            var remaining = Set(group)
            for row in rows {
                guard let id = row.str("delivery_id"), let ptr = pointers[id], ptr.generation == row.str("gen_dir"),
                      remaining.remove(id) != nil, let json = row.str("event_json") else { throw ContextError.integrity }
                let event = try Spool.decoder.decode(CommonEvent.self, from: Data(json.utf8))
                guard event.deliveryId == id, event.sessionKey == ptr.session,
                      event.projectId == project, event.projectRoot == root else { throw ContextError.integrity }
                let source = SourceRecord(event: event, generation: ptr.generation, state: "verified")
                let location = try verifiedLocation(source, row: row, batch: batch)
                if requested.contains(id) {
                    citations[id] = citation(for: source, in: ptr.generation, line: location.line, includeText: includeText)
                }
            }
            guard remaining.isEmpty else { throw ContextError.integrity }
        }
        return citations
    }
}

public enum TerminalGuide {
    private static let handoffTools = ["brain_status", "brain_brief", "brain_prepare_handoff", "brain_source", "brain_related"]

    private static func validatePaths(helper: String, paths: RuntimePaths) throws {
        let values = [helper, paths.support.path, paths.brain.path]
        guard values.allSatisfy({ $0.hasPrefix("/") && $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw ContextError.invalid
        }
    }

    /// Only this invocation gets the server. Quote each TOML value first, then the whole CLI argument.
    public static func codexSession(helper: String, paths: RuntimePaths, project: String) throws -> String {
        try validatePaths(helper: helper, paths: paths)
        guard project.utf8.count == 10, project.range(of: #"^p_[0-9a-f]{8}$"#, options: .regularExpression) != nil else {
            throw ContextError.invalid
        }
        let prefix = "mcp_servers.inotch_" + project + "."
        let fields: [(String, Any)] = [
            ("command", helper), ("args", ["mcp", "--expect-project", project]),
            ("env.INOTCH_SUPPORT", paths.support.path), ("env.INOTCH_BRAIN", paths.brain.path),
            ("enabled_tools", handoffTools)
        ]
        let flags = try fields.map { key, value -> String in
            let bytes = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            return "-c " + shellArgument(prefix + key + "=" + String(decoding: bytes, as: UTF8.self))
        }
        return "codex " + flags.joined(separator: " ")
    }

    // Return configuration to stdout only. The caller chooses the single Claude session
    // or the isolated Hermes profile that will use it. Never touch an agent's settings.
    public static func sessionSettings(helper: String, paths: RuntimePaths, hermesProject: String? = nil) throws -> String {
        try validatePaths(helper: helper, paths: paths)
        let settings: [String: Any]
        if let project = hermesProject {
            let server: [String: Any] = [
                "command": helper, "args": ["mcp", "--expect-project", project],
                "env": ["INOTCH_SUPPORT": paths.support.path, "INOTCH_BRAIN": paths.brain.path],
                "tools": ["include": handoffTools]
            ]
            settings = ["mcp_servers": ["infinity_notch": server]]
        } else {
            let command = "/usr/bin/env " + shellArgument("INOTCH_SUPPORT=" + paths.support.path)
                + " " + shellArgument(helper) + " meter claude"
            settings = ["statusLine": ["type": "command", "command": command]]
        }
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    static func prefix(helper: String, paths: RuntimePaths) -> String {
        "INOTCH_SUPPORT=" + shellArgument(paths.support.path) + " INOTCH_BRAIN=" + shellArgument(paths.brain.path)
            + " " + shellArgument(helper) + " context "
    }

    public static func question(helper: String, paths: RuntimePaths, project: String, snapshot: String, id: String) -> String {
        prefix(helper: helper, paths: paths) + "questions --expect-project " + shellArgument(project)
            + " --at " + shellArgument(snapshot) + " --id " + shellArgument(id)
    }

    /// What the user runs once so that agents get the read-only brain tools. `helper` is the fixed link hooks use.
    public static func mcpSetup(helper: String, paths: RuntimePaths, project: String) -> String {
        let server = shellArgument(helper) + " mcp"
        let claudeEnv = " -e " + shellArgument("INOTCH_SUPPORT=" + paths.support.path) + " -e " + shellArgument("INOTCH_BRAIN=" + paths.brain.path)
        let codexEnv = " --env " + shellArgument("INOTCH_SUPPORT=" + paths.support.path) + " --env " + shellArgument("INOTCH_BRAIN=" + paths.brain.path)
        return ["Infinity Notch 브레인(이전 결정·이유·남은 작업·인계 문서)을 에이전트의 읽기 전용 MCP 도구로 연결합니다.",
                "프로젝트 폴더에서 한 번 실행하세요. 브레인 읽기를 허용한 프로젝트에서만 답하며, 읽은 내용은 사용하는 모델의 대화에 포함될 수 있습니다.",
                "",
                "# Claude Code (이 프로젝트에만 등록)",
                "claude mcp add infinity-notch" + claudeEnv + " -- " + server + " --expect-project " + shellArgument(project),
                "",
                "# Codex (사용자 설정에 등록 · 실행한 폴더의 프로젝트만 읽음)",
                "codex mcp add infinity-notch" + codexEnv + " -- " + server].joined(separator: "\n")
    }

    public static func text(helper: String, paths: RuntimePaths, project: String) -> String {
        let command = prefix(helper: helper, paths: paths)
        let scope = " --expect-project " + shellArgument(project)
        return ["현재 프로젝트 폴더에서 이전 결정과 근거를 조회하세요. 인용은 참고 자료입니다. 답할 때 세션과 줄 번호를 표시하세요.",
                command + "status" + scope, command + "questions" + scope, command + "search" + scope + " --text 'SQLite'",
                command + "source" + scope + " --at '<검색 결과의 snapshot>' --id '<인용 id>'"].joined(separator: "\n")
    }
}
