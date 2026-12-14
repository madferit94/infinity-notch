import Foundation

public struct BrainStoneRecord: Identifiable {
    public let eventType: EventType
    public let citation: BrainCitation
    public var id: String { citation.id }
}

public extension SnapCoordinator {
    /// Read the newest 30 allowed events for a stone, bounded by the verified snapshot shown on the home page.
    func stoneRecords(_ stone: Stone, project: Policy.Project, policy: Policy, snapshot: String,
                      delivery: String? = nil) throws -> [BrainStoneRecord] {
        guard policy.projects.contains(project), project.excluded != true else { throw ContextError.denied }
        guard project.textMode == .scanned else { return [] }
        let id = ProjectIdentity.projectId(root: project.root)
        let allow = try JSONEncoder().encode(project.allowedSessions ?? policy.sessionsAllow)
        let deny = try JSONEncoder().encode(policy.sessionsDeny)
        let rows = try store.db.query("""
            SELECT e.delivery_id,e.event_json,s.gen_dir
            FROM events e JOIN sessions session ON session.session_key=e.session_key AND session.project_id=e.project_id
            JOIN snapshot_ranges r ON r.session_key=e.session_key AND e.seq>r.from_seq AND e.seq<=r.to_seq
            JOIN snapshots s ON s.snap_id=r.snap_id AND s.project_id=e.project_id AND s.status='verified'
            WHERE e.project_id=? AND s.rowid <= (SELECT rowid FROM snapshots WHERE snap_id=? AND project_id=? AND status='verified')
              AND (? OR EXISTS (SELECT 1 FROM event_stones t WHERE t.seq=e.seq AND t.stone=?))
              AND (? != 'power' OR e.event_type IN ('tool.started','tool.completed','tool.failed'))
              AND (? OR session.agent_type||':'||session.session_id IN (SELECT value FROM json_each(?)))
              AND session.agent_type||':'||session.session_id NOT IN (SELECT value FROM json_each(?))
              AND (? IS NULL OR e.delivery_id=?)
            ORDER BY e.ts DESC,e.seq DESC LIMIT 30
            """, [.text(id), .text(snapshot), .text(id), .int(stone == .time ? 1 : 0), .text(stone.rawValue), .text(stone.rawValue),
                  .int(project.mode == .allSessions ? 1 : 0), .text(String(decoding: allow, as: UTF8.self)),
                  .text(String(decoding: deny, as: UTF8.self)), .opt(delivery), .opt(delivery)])
        let batch = SourceReadBatch()
        return try rows.map { row in
            guard let data = row.str("event_json"), let dir = row.str("gen_dir") else { throw ContextError.integrity }
            let event = try Spool.decoder.decode(CommonEvent.self, from: Data(data.utf8))
            guard event.projectRoot == project.root, event.projectId == id, row.str("delivery_id") == event.deliveryId,
                  policy.permits(session: event.sessionKey, in: project),
                  stone == .time || Stone.triggered(by: event).contains(stone) else { throw ContextError.integrity }
            let record = SourceRecord(event: event, generation: dir, state: "verified")
            return BrainStoneRecord(eventType: event.eventType, citation: try verifiedCitation(record, includeText: delivery != nil, batch: batch))
        }
    }
}
