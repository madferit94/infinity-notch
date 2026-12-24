import Foundation

/// Typed relations the ledger supports beyond decisions: which session of which agent changed which file.
/// Every relation carries the events it was read from; nothing is inferred from text.
public struct FileHistory: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public let deliveryId, sessionKey, sessionId, tool: String
        public let agent: AgentType
        public let timestamp: Date
        public let mock: Bool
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
        if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        return Renderer.home(path)
    }
}

public extension Store {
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

    /// Adds the most recently changed files and the sessions that changed them. A file two agents both touched
    /// becomes the visible link between their sessions.
    func addingFiles(_ history: [FileHistory], root: String, permits: (String) -> Bool) -> BrainGraph {
        var nodes = nodes, links = links
        var known = Set(nodes.map(\.id))
        // Filter before limiting, and order by the newest change the reader may see: neither the files nor the
        // recent activity of a session the reader may not see can use up the limit or move a file forward.
        let visible = history.compactMap { file -> (file: FileHistory, allowed: [FileHistory.Change])? in
            let allowed = file.changes.filter { permits($0.sessionKey) }
            return allowed.isEmpty ? nil : (file, allowed)
        }.sorted { a, b in
            let (x, y) = (a.allowed[0].timestamp, b.allowed[0].timestamp)
            return x != y ? x > y : a.file.path < b.file.path
        }
        for (file, allowed) in visible.prefix(Self.fileLimit) {
            let id = "file/" + file.path, shown = FileHistory.display(file.path, root: root)
            let sessions = Set(allowed.map(\.sessionKey)).count
            nodes.append(.init(id: id, kind: "file", label: shown,
                               detail: "변경 \(allowed.count)회 · 세션 \(sessions)개" + (shown.hasPrefix("~") || shown.hasPrefix("/") ? " · 프로젝트 밖" : ""),
                               status: ""))
            for (key, group) in Dictionary(grouping: allowed, by: \.sessionKey).sorted(by: { $0.key < $1.key }) {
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
