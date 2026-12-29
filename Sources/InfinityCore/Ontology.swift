import Foundation

/// Typed relations the ledger supports beyond decisions: which session of which agent changed which file.
/// Every relation carries the events it was read from; nothing is inferred from text.
public struct FileHistory: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public let deliveryId, sessionKey, sessionId, tool: String
        public let agent: AgentType
        public let timestamp: Date
        public let mock: Bool
        /// The name the policy and citations use for this session. The ledger key can carry a project suffix when
        /// the same session id was first seen in another project, and must not be used for permission checks.
        public var policySession: String { agent.rawValue + ":" + sessionId }
    }
    public let path: String
    /// Newest first.
    public let changes: [Change]

    public var sessions: [String] { Array(Set(changes.map(\.sessionKey))).sorted() }
    /// "Claude Code 2세션 · Codex 1세션": distinct sessions per agent, most sessions first.
    public var agentSummary: String {
        Dictionary(grouping: changes, by: \.agent).map { ($0.key.title, Set($0.value.map(\.sessionKey)).count) }
            .sorted { ($1.1, $0.0) < ($0.1, $1.0) }.map { "\($0.0) \($0.1)세션" }.joined(separator: " · ")
    }

    /// Shown relative to the project when inside it, with the home folder shortened otherwise.
    public static func display(_ path: String, root: String) -> String {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)).precomposedStringWithCanonicalMapping }
        return Renderer.home(path)
    }
}

/// What one session of one agent did in a project, counted from its ledger records: event types, exit codes and
/// the paths of files changed with an editing tool. The only text taken is the start of the first request, which
/// says what the session was about (absent when the project stores no text).
public struct SessionDigest: Equatable, Sendable, Encodable {
    public static let topicLength = 70

    public let sessionKey, agent, sessionId: String
    /// The name the policy and citations use for this session (`agent:sessionId`).
    public let policySession: String
    public let first, last: Date
    public let requests, tools, failures: Int
    /// Distinct, in order of first change. A file changed by a shell command is not known here.
    public let filesChanged: [String]
    /// The start of the first request, on one line, markers left out.
    public let topic: String?
    public let viaPaseo, mock: Bool
    /// The session's first record, which shows that it ran in this project.
    public let firstEvent: String
    /// The orchestrator agent that started the session, and a record that carries its id.
    public let paseoId, paseoEvent: String?

    /// One digest per session, most recently active first. `events` may be in any order.
    public static func digests(_ events: [StoredEvent]) -> [SessionDigest] {
        var groups: [String: [StoredEvent]] = [:]
        for stored in events { groups[stored.sessionKey, default: []].append(stored) }
        return groups.map { key, unordered -> SessionDigest in
            let group = unordered.sorted { $0.seq < $1.seq }
            var files: [String] = [], seen = Set<String>()
            var requests = 0, tools = 0, failures = 0
            var topic: String?
            for stored in group {
                let e = stored.event
                switch e.eventType {
                case .promptSubmitted:
                    if e.isAgentNotification { break }
                    requests += 1
                    if topic == nil, let text = e.payload["text"] {
                        let line = MarkerParser.stripMarkers(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        if !line.isEmpty { topic = line.count > topicLength ? line.prefix(topicLength) + "…" : line }
                    }
                case .toolCompleted, .toolFailed:
                    tools += 1
                    let failed = e.eventType == .toolFailed || e.payload["exit_code"].flatMap(Int.init).map { $0 != 0 } == true
                    if failed { failures += 1 }
                    if !failed, EditCapture.tools.contains(e.payload["tool_name"] ?? ""), let changed = e.payload["files"] {
                        for path in changed.split(separator: "\n").map(String.init) where seen.insert(path).inserted { files.append(path) }
                    }
                default: break
                }
            }
            let first = group[0].event
            let times = group.map(\.event.timestamp)
            return SessionDigest(sessionKey: key, agent: first.agentType.title, sessionId: first.sessionId,
                                 policySession: first.sessionKey,
                                 first: times.min() ?? first.timestamp, last: times.max() ?? first.timestamp,
                                 requests: requests, tools: tools, failures: failures, filesChanged: files, topic: topic,
                                 viaPaseo: group.contains { $0.event.providerKeys["paseo_id"] != nil },
                                 mock: group.contains { $0.event.origin == .devMock },
                                 firstEvent: first.deliveryId,
                                 paseoId: group.lazy.compactMap { $0.event.providerKeys["paseo_id"] }.first,
                                 paseoEvent: group.first { $0.event.providerKeys["paseo_id"] != nil }?.event.deliveryId)
        }.sorted { ($0.last, $0.sessionKey) > ($1.last, $1.sessionKey) }
    }

    /// "요청 1 · 도구 4 · 실패 1 · 바꾼 파일 2"
    public var summary: String {
        // Codex with untrusted hooks, or a session opened and closed: say so instead of "요청 0 · 도구 0".
        guard requests > 0 || tools > 0 else { return "시작·종료 기록만" }
        var parts = ["요청 \(requests)", "도구 \(tools)"]
        if failures > 0 { parts.append("실패 \(failures)") }
        if !filesChanged.isEmpty { parts.append("바꾼 파일 \(filesChanged.count)") }
        return parts.joined(separator: " · ")
    }
}

public extension Store {
    /// Every record of the project that a verified snapshot covers: what a reader outside the snap transaction may see.
    func verifiedEvents(project: String) throws -> [StoredEvent] {
        try locked {
            try decodeEvents(db.query("""
                SELECT e.* FROM events e WHERE e.project_id=? AND EXISTS (
                  SELECT 1 FROM snapshot_ranges r JOIN snapshots n ON n.snap_id=r.snap_id
                  WHERE r.session_key=e.session_key AND e.seq>r.from_seq AND e.seq<=r.to_seq
                    AND n.project_id=e.project_id AND n.status='verified')
                ORDER BY e.seq
                """, [.text(project)]))
        }
    }

    /// Files changed in a project, newest change first. `verifiedOnly` keeps events that a verified snapshot covers,
    /// which is what a reader outside the snap transaction may see.
    func fileHistory(project: String, verifiedOnly: Bool = true) throws -> [FileHistory] {
        try locked {
            let covered = verifiedOnly ? """
                 AND EXISTS (SELECT 1 FROM snapshot_ranges r JOIN snapshots n ON n.snap_id=r.snap_id
                   WHERE r.session_key=e.session_key AND e.seq>r.from_seq AND e.seq<=r.to_seq
                     AND n.project_id=e.project_id AND n.status='verified')
                """ : ""
            let rows = try db.query("""
                SELECT k.content AS path, e.delivery_id, e.session_key, e.ts, e.origin, s.agent_type, s.session_id,
                       coalesce(json_extract(e.event_json,'$.payload.tool_name'),'') AS tool
                FROM knowledge_items k JOIN item_sources i ON i.item_id=k.item_id
                JOIN events e ON e.delivery_id=i.delivery_id AND e.project_id=k.project_id
                JOIN sessions s ON s.session_key=e.session_key
                WHERE k.project_id=? AND k.kind='file_changed'\(covered)
                ORDER BY e.ts DESC, e.seq DESC
                """, [.text(project)])
            var order: [String] = [], changes: [String: [FileHistory.Change]] = [:]
            for row in rows {
                guard let path = row.str("path"), let id = row.str("delivery_id"), let key = row.str("session_key"),
                      let session = row.str("session_id"), let agent = row.str("agent_type").flatMap(AgentType.init(rawValue:)),
                      let time = row.str("ts").flatMap(ISOTime.date) else { throw CocoaError(.fileReadCorruptFile) }
                if changes[path] == nil { order.append(path) }
                changes[path, default: []].append(.init(deliveryId: id, sessionKey: key, sessionId: session, tool: row.str("tool") ?? "",
                                                        agent: agent, timestamp: time, mock: row.str("origin") == EventOrigin.devMock.rawValue))
            }
            return order.map { FileHistory(path: $0, changes: changes[$0] ?? []) }
        }
    }
}

public extension BrainGraph {
    static let fileLimit = 12

    /// Says on each session node what that session did ("세션 id · 요청 1 · 도구 2 · 바꾼 파일 1").
    func describingSessions(_ digests: [SessionDigest]) -> BrainGraph {
        let summary = Dictionary(digests.map { ("session/" + $0.policySession, $0.summary) }, uniquingKeysWith: { first, _ in first })
        return BrainGraph(nodes: nodes.map { node in
            guard node.kind == "session", let text = summary[node.id] else { return node }
            return .init(id: node.id, kind: node.kind, label: node.label, detail: node.detail + " · " + text, status: node.status)
        }, links: links, awaitingVerification: awaitingVerification)
    }

    /// Adds the most recently changed files and the sessions that changed them. A file two agents both touched
    /// becomes the visible link between their sessions.
    /// `permits` receives the policy name of a session (`agent:sessionId`), as decisions' citations do.
    func addingFiles(_ history: [FileHistory], root: String, permits: (String) -> Bool) -> BrainGraph {
        var nodes = nodes, links = links
        var known = Set(nodes.map(\.id))
        // Filter before limiting, and order by the newest change the reader may see: neither the files nor the
        // recent activity of a session the reader may not see can use up the limit or move a file forward.
        let visible = history.compactMap { file -> (file: FileHistory, allowed: [FileHistory.Change])? in
            let allowed = file.changes.filter { permits($0.policySession) }
            return allowed.isEmpty ? nil : (file, allowed)
        }.sorted { a, b in
            let (x, y) = (a.allowed[0].timestamp, b.allowed[0].timestamp)
            return x != y ? x > y : a.file.path < b.file.path
        }
        for (file, allowed) in visible.prefix(Self.fileLimit) {
            let id = "file/" + file.path, shown = FileHistory.display(file.path, root: root)
            let sessions = Set(allowed.map(\.policySession)).count
            nodes.append(.init(id: id, kind: "file", label: shown,
                               detail: "변경 \(allowed.count)회 · 세션 \(sessions)개" + (shown.hasPrefix("~") || shown.hasPrefix("/") ? " · 프로젝트 밖" : ""),
                               status: ""))
            for (key, group) in Dictionary(grouping: allowed, by: \.policySession).sorted(by: { $0.key < $1.key }) {
                guard let first = group.first else { continue }
                let session = "session/" + key
                if known.insert(session).inserted {
                    nodes.append(.init(id: session, kind: "session", label: first.agent.title, detail: first.sessionId, status: ""))
                }
                links.append(.init(record: id, session: session, evidence: group.map {
                    .init(id: $0.deliveryId, excerpt: ($0.tool.isEmpty ? "파일 변경" : $0.tool) + " · " + shown,
                          timestamp: ISOTime.string($0.timestamp), mock: $0.mock)
                }))
            }
        }
        return BrainGraph(nodes: nodes, links: links, awaitingVerification: awaitingVerification)
    }
}
