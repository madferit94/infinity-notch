import Foundation

/// Project-local relations from published decision versions to their cited session events.
public struct BrainGraph: Encodable {
    public struct Node: Encodable {
        public let id, kind, label, detail, status: String
    }
    public struct Evidence: Encodable {
        public let id, excerpt, timestamp: String
        public let mock: Bool
    }
    public struct Link: Encodable {
        public let record, session: String
        public var evidence: [Evidence]
    }

    public let nodes: [Node]
    public let links: [Link]
    public let awaitingVerification: Bool
}

public extension Store {
    func brainGraph(project: String) throws -> BrainGraph {
        try locked {
            let args: [SQLValue] = [.text(project)]
            let latest = try db.query("SELECT status FROM snapshots WHERE project_id=? ORDER BY rowid DESC LIMIT 1", args).first
            let rows = try db.query("""
                SELECT v.version_id, v.kind, v.statement, v.reason, v.status, e.delivery_id, e.event_json, e.session_key
                FROM decision_versions v JOIN snapshots published ON published.snap_id=v.computed_in_snap
                  AND published.project_id=v.project_id AND published.status='verified'
                JOIN json_each(v.sources_json) cited
                JOIN events e ON e.delivery_id=cited.value AND e.project_id=v.project_id
                WHERE v.project_id=? AND EXISTS (
                  SELECT 1 FROM snapshot_ranges r JOIN snapshots s ON s.snap_id=r.snap_id
                  WHERE r.session_key=e.session_key AND e.seq>r.from_seq AND e.seq<=r.to_seq
                    AND s.project_id=e.project_id AND s.status='verified')
                ORDER BY v.first_ts DESC, v.version_id, e.seq
                """, args)
            var nodes: [BrainGraph.Node] = [], seen = Set<String>()
            struct Pair: Hashable { let record, session: String }
            var links: [BrainGraph.Link] = [], indices: [Pair: Int] = [:]
            for row in rows {
                guard let id = row.str("version_id"), let key = row.str("session_key"),
                      let kind = row.str("kind"), let statement = row.str("statement"),
                      let status = row.str("status"), let json = row.str("event_json") else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let event = try Spool.decoder.decode(CommonEvent.self, from: Data(json.utf8))
                let session = "session/" + key
                if seen.insert(id).inserted {
                    nodes.append(.init(id: id, kind: kind, label: statement, detail: row.str("reason") ?? "", status: status))
                }
                if seen.insert(session).inserted {
                    nodes.append(.init(id: session, kind: "session", label: event.agentType.title, detail: event.sessionId, status: ""))
                }
                let pair = Pair(record: id, session: session)
                let index = indices[pair] ?? links.count
                if index == links.count {
                    indices[pair] = index
                    links.append(.init(record: id, session: session, evidence: []))
                }
                let source = SourceRecord(event: event, generation: nil, state: nil)
                links[index].evidence.append(.init(id: event.deliveryId, excerpt: source.excerpt ?? "",
                    timestamp: ISOTime.string(event.timestamp), mock: event.origin == .devMock))
            }
            return BrainGraph(nodes: nodes, links: links,
                              awaitingVerification: latest.map { $0.str("status") != "verified" } ?? false)
        }
    }
}

public extension SnapCoordinator {
    /// Decisions and todos with their source sessions, plus recently changed files with the sessions that changed them.
    func verifiedGraph(project: Policy.Project, policy: Policy) throws -> BrainGraph {
        let graph = try decisionGraph(project: project, policy: policy)
        let id = ProjectIdentity.projectId(root: project.root)
        let permits = { (session: String) in policy.permits(session: session, in: project) }
        let digests = SessionDigest.digests(try store.verifiedEvents(project: id).filter { permits($0.event.sessionKey) })
        return graph.addingFiles(try store.fileHistory(project: id), root: project.root, permits: permits)
            .describingSessions(digests)
    }

    private func decisionGraph(project: Policy.Project, policy: Policy) throws -> BrainGraph {
        let result = try context(project: project, policy: policy)
        let latest = try store.db.query("SELECT status FROM snapshots WHERE project_id=? ORDER BY rowid DESC LIMIT 1",
                                        [.text(result.project)]).first
        let pending = latest.map { $0.str("status") != "verified" } ?? false
        // Pre-index releases had a verified graph. Only reuse it when no historical source needs filtering.
        if result.state == "legacy_snapshot", project.textMode == .scanned, project.mode == .allSessions,
           policy.sessionsDeny.isEmpty, !pending { return try store.brainGraph(project: result.project) }
        var nodes: [BrainGraph.Node] = [], links: [BrainGraph.Link] = [], sessions = Set<String>()
        for entry in result.entries {
            nodes.append(.init(id: entry.id, kind: entry.kind, label: entry.title, detail: entry.reason, status: entry.state))
            for (key, sources) in Dictionary(grouping: entry.citations, by: \.sessionKey).sorted(by: { $0.key < $1.key }) {
                guard let first = sources.first else { continue }
                let id = "session/" + key
                if sessions.insert(id).inserted {
                    nodes.append(.init(id: id, kind: "session", label: first.agent, detail: first.session, status: ""))
                }
                links.append(.init(record: entry.id, session: id, evidence: sources.map {
                    .init(id: $0.id, excerpt: $0.excerpt, timestamp: $0.timestamp, mock: $0.mock)
                }))
            }
        }
        return BrainGraph(nodes: nodes, links: links, awaitingVerification: pending)
    }
}
