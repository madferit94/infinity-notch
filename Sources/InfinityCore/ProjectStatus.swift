import Foundation

/// What the brain holds for each allowed project, as counts (no text): for `inotch status`.
/// Read-only, from the ledger of the latest snap. Needs no read permission: nothing a session said is shown.
public struct ProjectStatus: Equatable, Sendable {
    public let root: String
    public let slug: String?
    public let decisions, candidates, openTodos, doneTodos, claimedTodos: Int
    public let sessions, snapshots: Int
    /// Snapshots that were committed but did not verify (a publication is held back, or a write failed).
    public let unverifiedSnapshots: Int
    /// Records that a snap could still turn into wiki lines.
    public let unsavedContent: Int
    public let lastSnap: Date?
    /// False for a project that only shows session status (wiki storage off): it has sessions but never snaps.
    public var wikiEnabled = true

    /// One per project in the policy, in its order. A project nothing was received for yet has zeros.
    public static func load(paths: RuntimePaths) throws -> [ProjectStatus] {
        let policy = try Policy.current(at: paths.policy)
        let file = paths.brain.appendingPathComponent("memory.db")
        var info = stat()
        let db: SQLiteDB?
        if lstat(file.path, &info) == 0 { db = try SQLiteDB(path: file.path, readOnly: true) }
        else if errno == ENOENT { db = nil }                       // nothing received yet
        else { throw CocoaError(.fileReadNoPermission) }           // a ledger that cannot be looked at is not "empty"
        return try policy.projects.map { project in
            let id = ProjectIdentity.projectId(root: project.root)
            guard let db else {
                return ProjectStatus(root: project.root, slug: nil, decisions: 0, candidates: 0, openTodos: 0, doneTodos: 0,
                                     claimedTodos: 0, sessions: 0, snapshots: 0, unverifiedSnapshots: 0, unsavedContent: 0, lastSnap: nil,
                                     wikiEnabled: project.wikiEnabled)
            }
            func count(_ sql: String) throws -> Int { Int(try db.query(sql, [.text(id)]).first?.int("n") ?? 0) }
            func versions(_ condition: String) throws -> Int {
                try count("SELECT count(*) AS n FROM decision_versions WHERE project_id=? AND " + condition)
            }
            let snaps = try db.query("SELECT count(*) AS n, max(created_at) AS last FROM snapshots WHERE project_id=? AND status='verified'",
                                     [.text(id)]).first
            return ProjectStatus(
                root: project.root,
                slug: try db.query("SELECT slug FROM projects WHERE project_id=?", [.text(id)]).first?.str("slug"),
                decisions: try versions("kind='decision' AND status='current'"),
                candidates: try versions("kind='decision' AND status='pending' AND pending_reason='semantic_inference'"),
                openTodos: try versions("kind='todo' AND status='open'"),
                doneTodos: try versions("kind='todo' AND status='done'"),
                claimedTodos: try versions("kind='todo' AND status='done_claimed'"),
                // Sessions as the notch lists them. A project with wiki storage off has sessions and no records, so
                // rows are counted, not records; an orchestrator's placeholder row for an agent whose own session is
                // known is that same session, not a second one.
                sessions: Int(try db.query("""
                    SELECT count(*) AS n FROM sessions s WHERE s.project_id=? AND NOT (s.session_id LIKE ? AND (
                      SELECT count(DISTINCT b.session_key) FROM paseo_links a JOIN paseo_links b ON b.paseo_id=a.paseo_id AND b.session_key!=a.session_key
                      JOIN sessions n ON n.session_key=b.session_key
                      WHERE a.session_key=s.session_key AND n.project_id=s.project_id AND n.agent_type=s.agent_type AND n.session_id NOT LIKE ?) = 1)
                    """, [.text(id), .text(PaseoLink.placeholderPrefix + "%"), .text(PaseoLink.placeholderPrefix + "%")]).first?.int("n") ?? 0),
                snapshots: Int(snaps?.int("n") ?? 0),
                unverifiedSnapshots: try count("SELECT count(*) AS n FROM snapshots WHERE project_id=? AND status!='verified'"),
                unsavedContent: try count("""
                    SELECT count(*) AS n FROM events e JOIN sessions s ON s.session_key=e.session_key
                    WHERE e.project_id=? AND e.seq > s.last_snapped_seq
                      AND e.event_type IN ('prompt.submitted','tool.completed','tool.failed','turn.stopped')
                    """),
                lastSnap: snaps?.str("last").flatMap(ISOTime.date),
                wikiEnabled: project.wikiEnabled)
        }
    }

    /// "결정 2 · 후보 1 · 남은 작업 1 (완료 2, 완료 주장 1) · 세션 17 · 저장 안 한 기록 3건"
    public var summary: String {
        var parts = ["결정 \(decisions)"]
        if candidates > 0 { parts.append("검토할 후보 \(candidates)") }
        var todos = "남은 작업 \(openTodos)"
        let closed = [doneTodos > 0 ? "완료 \(doneTodos)" : nil, claimedTodos > 0 ? "완료 주장 \(claimedTodos)" : nil].compactMap { $0 }
        if !closed.isEmpty { todos += " (" + closed.joined(separator: ", ") + ")" }
        parts.append(todos)
        parts.append("세션 \(sessions)")
        parts.append(unsavedContent > 0 ? "저장 안 한 기록 \(unsavedContent)건" : "저장 안 한 기록 없음")
        return parts.joined(separator: " · ")
    }
}
