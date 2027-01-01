import Foundation

public enum ISOTime {
    // Fixed-width UTC with milliseconds → lexicographic order == time order.
    // Foundation formatters are expensive to configure. Each calling thread owns its immutable setup.
    private static var formatter: ISO8601DateFormatter {
        let cache = Thread.current.threadDictionary
        let key = "InfinityCore.ISOTime.UTC.milliseconds"
        if let formatter = cache[key] as? ISO8601DateFormatter { return formatter }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        cache[key] = formatter
        return formatter
    }
    public static func string(_ d: Date) -> String { formatter.string(from: d) }
    public static func date(_ s: String) -> Date? { written(s) ?? formatter.date(from: s) }

    /// Reads the one shape `string(_:)` writes, `yyyy-MM-ddTHH:mm:ss.SSSZ`, without the Foundation formatter.
    /// A snap decodes every stored event of its project, and the formatter was two thirds of that time.
    /// Anything that is not exactly this shape returns nil and goes to the formatter, so results do not change.
    static func written(_ s: String) -> Date? {
        var s = s
        return s.withUTF8 { b -> Date? in
            guard b.count == 24, b[4] == 45, b[7] == 45, b[10] == 84, b[13] == 58, b[16] == 58, b[19] == 46, b[23] == 90 else { return nil }
            func number(_ from: Int, _ count: Int) -> Int? {
                var n = 0
                for i in from..<(from + count) {
                    let digit = Int(b[i]) - 48
                    guard digit >= 0, digit <= 9 else { return nil }
                    n = n * 10 + digit
                }
                return n
            }
            guard let y = number(0, 4), let mo = number(5, 2), let d = number(8, 2), let h = number(11, 2),
                  let mi = number(14, 2), let sec = number(17, 2), let ms = number(20, 3),
                  y >= 1970, y <= 2999, mo >= 1, mo <= 12, d >= 1, h <= 23, mi <= 59, sec <= 59 else { return nil }
            let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
            let length = mo == 2 ? (leap ? 29 : 28) : ([4, 6, 9, 11].contains(mo) ? 30 : 31)
            guard d <= length else { return nil }
            // Days since 1970-01-01 in the Gregorian calendar (Howard Hinnant's days_from_civil).
            let yy = mo <= 2 ? y - 1 : y
            let era = yy / 400, yearOfEra = yy - era * 400
            let dayOfYear = (153 * (mo > 2 ? mo - 3 : mo + 9) + 2) / 5 + d - 1
            let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
            let days = era * 146_097 + dayOfEra - 719_468
            let millis = (((days * 24 + h) * 60 + mi) * 60 + sec) * 1000 + ms
            return Date(timeIntervalSince1970: Double(millis) / 1000)
        }
    }
}

public struct StoredEvent: Sendable, Equatable {
    public let sessionKey: String
    public let seq: Int64
    public let event: CommonEvent
    public let dupGroupId: String?
    public let dupStatus: String
}

/// 최근 한 프로젝트의 디코딩 결과만 메모리에 둔다. 원장 행과 권한은 매 스냅에서 다시 검사한다.
final class SnapHistory {
    let project: String
    private var entries: [Int64: (json: String, event: CommonEvent)] = [:]
    private var bytes = 0
    private(set) var hits = 0
    var count: Int { entries.count }

    init(project: String = "") { self.project = project }

    func decode(_ json: String, seq: Int64) throws -> CommonEvent {
        // Swift 문자열 동등성은 유니코드 정규화 차이를 무시하므로 UTF-8 바이트를 비교한다.
        if let previous = entries[seq], json.utf8.count == previous.json.utf8.count,
           json.withCString({ a in previous.json.withCString { b in memcmp(a, b, json.utf8.count) == 0 } }) {
            hits += 1
            return previous.event
        }
        let event = try Spool.decoder.decode(CommonEvent.self, from: Data(json.utf8))
        if let old = entries.removeValue(forKey: seq) { bytes -= old.json.utf8.count }
        if entries.count < 24_000, bytes + json.utf8.count <= 16 * 1024 * 1024 {
            entries[seq] = (json, event)
            bytes += json.utf8.count
        }
        return event
    }
}

/// SQLite ledger: events, sessions, knowledge, decisions, snapshots, publications (DATA_MODEL v2 §2).
/// Single writer: only the app process opens it. The hook helper never does.
public final class Store {
    public let db: SQLiteDB
    private let lock = NSRecursiveLock()

    public init(path: String, readOnly: Bool = false) throws {
        db = try SQLiteDB(path: path, readOnly: readOnly)
        if readOnly { return }
        try migrate()
        try indexHistoricalStones()
    }

    public func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }

    /// After an erase: deleted rows are gone from every query, but their bytes stay readable inside the database
    /// file and its write-ahead log until something overwrites them. Rebuilding the file drops those pages and the
    /// log is emptied. Best effort: a reader holding the file open makes this wait and then give up, which leaves
    /// the erase itself as it was. Returns whether the file was rebuilt.
    @discardableResult
    public func scrub() -> Bool {
        locked { (try? db.exec("PRAGMA wal_checkpoint(TRUNCATE); VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")) != nil }
    }

    private func migrate() throws {
        try db.exec("""
        CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);
        CREATE TABLE IF NOT EXISTS projects (
          project_id TEXT PRIMARY KEY, slug TEXT UNIQUE, root_path TEXT NOT NULL, created_at TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS sessions (
          session_key TEXT PRIMARY KEY, agent_type TEXT NOT NULL, session_id TEXT NOT NULL,
          project_id TEXT NOT NULL REFERENCES projects(project_id),
          status TEXT NOT NULL DEFAULT 'unknown', status_ts TEXT, started_at TEXT, last_event_at TEXT,
          last_snapped_seq INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS paseo_links (
          session_key TEXT NOT NULL REFERENCES sessions(session_key), paseo_id TEXT NOT NULL, origin TEXT NOT NULL, last_received TEXT,
          PRIMARY KEY(session_key, paseo_id, origin));
        CREATE TABLE IF NOT EXISTS events (
          seq INTEGER PRIMARY KEY AUTOINCREMENT, delivery_id TEXT NOT NULL UNIQUE,
          session_key TEXT NOT NULL REFERENCES sessions(session_key), agent_id TEXT NOT NULL,
          project_id TEXT NOT NULL REFERENCES projects(project_id), event_type TEXT NOT NULL, ts TEXT NOT NULL,
          origin TEXT NOT NULL, event_json TEXT NOT NULL, payload_hash TEXT NOT NULL,
          dup_group_id TEXT, dup_status TEXT NOT NULL DEFAULT 'none');
        CREATE TABLE IF NOT EXISTS event_stones(seq INTEGER REFERENCES events(seq), stone TEXT NOT NULL, PRIMARY KEY(seq,stone));
        CREATE INDEX IF NOT EXISTS events_session_seq ON events(session_key, seq);
        CREATE INDEX IF NOT EXISTS events_latest_prompt ON events(session_key, ts DESC, seq DESC)
          WHERE event_type='prompt.submitted';
        CREATE INDEX IF NOT EXISTS events_mock_session ON events(session_key) WHERE origin='dev_mock';
        CREATE INDEX IF NOT EXISTS paseo_agent_sessions ON paseo_links(paseo_id, session_key);
        CREATE TABLE IF NOT EXISTS knowledge_items (
          item_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, kind TEXT NOT NULL, stone TEXT NOT NULL,
          content TEXT NOT NULL, attrs_json TEXT, verification TEXT NOT NULL,
          first_ts TEXT NOT NULL, last_ts TEXT NOT NULL, first_snap TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS item_sources (item_id TEXT NOT NULL, delivery_id TEXT NOT NULL, PRIMARY KEY(item_id, delivery_id));
        CREATE TABLE IF NOT EXISTS semantic_batches (
          snap_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, candidates TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS semantic_project ON semantic_batches(project_id);
        CREATE TABLE IF NOT EXISTS decision_versions (
          version_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, kind TEXT NOT NULL, topic_key TEXT NOT NULL,
          statement TEXT NOT NULL, reason TEXT, status TEXT NOT NULL, superseded_by TEXT, pending_reason TEXT,
          first_ts TEXT NOT NULL, sources_json TEXT NOT NULL, computed_in_snap TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS snapshots (
          snap_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, kind TEXT NOT NULL, status TEXT NOT NULL,
          gen_dir TEXT NOT NULL, manifest_sha TEXT NOT NULL,
          compact_status TEXT NOT NULL DEFAULT 'not_requested', switch_status TEXT NOT NULL DEFAULT 'not_requested',
          counts_json TEXT, error TEXT, created_at TEXT NOT NULL, committed_at TEXT, verified_at TEXT);
        CREATE TABLE IF NOT EXISTS snapshot_ranges (
          snap_id TEXT NOT NULL, session_key TEXT NOT NULL, from_seq INTEGER NOT NULL, to_seq INTEGER NOT NULL,
          PRIMARY KEY(snap_id, session_key));
        CREATE TABLE IF NOT EXISTS edit_repairs (
          path TEXT PRIMARY KEY, snap_id TEXT NOT NULL, archive TEXT NOT NULL, expected TEXT);
        CREATE TABLE IF NOT EXISTS publications (
          path TEXT PRIMARY KEY, published_sha TEXT, published_snap TEXT, pending_snap TEXT, pending_sha TEXT,
          state TEXT NOT NULL, detail TEXT);
        CREATE TABLE IF NOT EXISTS erasures (
          erase_id TEXT PRIMARY KEY, erased_at TEXT NOT NULL, snapshots INTEGER NOT NULL, events INTEGER NOT NULL,
          state TEXT NOT NULL, staging TEXT, paths_json TEXT);
        INSERT OR IGNORE INTO meta(k, v) VALUES ('schema_version', '1');
        """)
        if try !db.query("PRAGMA table_info(paseo_links)").contains(where: { $0.str("name") == "last_received" }) {
            try db.exec("ALTER TABLE paseo_links ADD COLUMN last_received TEXT")
        }
        if try !db.query("PRAGMA table_info(sessions)").contains(where: { $0.str("name") == "mock_status" }) {
            try db.exec("ALTER TABLE sessions ADD COLUMN mock_status INTEGER NOT NULL DEFAULT 0")
        }
        // Each column on its own: stopping between the two used to leave the second one missing for good.
        for (column, type) in [("hidden_seq", "INTEGER"), ("hidden_status", "TEXT")]
        where try !db.query("PRAGMA table_info(sessions)").contains(where: { $0.str("name") == column }) {
            try db.exec("ALTER TABLE sessions ADD COLUMN \(column) \(type)")
        }
    }

    func indexStones(event: CommonEvent, seq: Int64) throws {
        for stone in Stone.triggered(by: event) {
            try db.run("INSERT OR IGNORE INTO event_stones VALUES (?,?)", [.int(seq), .text(stone.rawValue)])
        }
    }

    private func indexHistoricalStones() throws {
        guard try db.query("SELECT 1 FROM meta WHERE k='stone_index_v2'").isEmpty else { return }
        try db.transaction {
            var cursor: Int64 = 0
            while true {
                let events = try decodeEvents(db.query("SELECT * FROM events WHERE seq>? ORDER BY seq LIMIT 250", [.int(cursor)]))
                guard let last = events.last else { break }
                for e in events { try indexStones(event: e.event, seq: e.seq) }
                cursor = last.seq
            }
            try db.run("INSERT OR REPLACE INTO meta VALUES ('stone_index_v2','1')")
        }
    }

    public func stoneStates(session: String) throws -> [Stone: StoneState] {
        let rows = try db.query("""
            SELECT es.stone, max(CASE WHEN e.seq>s.last_snapped_seq THEN 3 WHEN n.status='verified' THEN 1 ELSE 2 END) AS priority
            FROM events e JOIN sessions s ON s.session_key=e.session_key JOIN event_stones es ON es.seq=e.seq
            LEFT JOIN snapshot_ranges r ON r.session_key=e.session_key AND e.seq>r.from_seq AND e.seq<=r.to_seq
            LEFT JOIN snapshots n ON n.snap_id=r.snap_id WHERE e.session_key=? GROUP BY es.stone
            """, [.text(session)])
        var states: [Stone: StoneState] = [:]
        for row in rows {
            if let stone = Stone(rawValue: row.str("stone") ?? "") {
                switch row.int("priority") {
                case 3: states[stone] = .active
                case 1: states[stone] = .synced
                default: states[stone] = .error
                }
            }
        }
        return states
    }

    // MARK: events

    /// Inserts a sanitized event. Returns false if this delivery was already stored (re-processing).
    @discardableResult
    public func insert(_ original: CommonEvent) throws -> Bool {
        let e = EditCapture.sanitized(original)
        guard CommonEvent.safeIdentifier(e.sessionId) else { throw CocoaError(.coderInvalidValue) }
        return try locked {
            try db.transaction {
                if try eventExists(deliveryId: e.deliveryId) { return false }
                if let existing = try project(e.projectId), existing.root != e.projectRoot {
                    throw CocoaError(.coderInvalidValue)
                }
                if e.eventType == .statusObserved, e.sessionId.hasPrefix(PaseoLink.placeholderPrefix),
                   let id = e.providerKeys["paseo_id"], let native = try nativeSession(paseoId: id, agent: e.agentType, project: e.projectId) {
                    // Same Paseo agent already known through its own hooks: one row, newest observation wins.
                    guard e.origin == .paseoSnapshot || e.origin == .devMock else { throw CocoaError(.coderInvalidValue) }
                    try linkPaseo(sessionKey: native, paseoId: id, event: e)
                    return try applyStatus(e, to: native)
                }
                // One provider session id seen in two projects: the first keeps the plain key, the other gets a
                // suffixed row. If the first project was erased since, the other keeps the row it already has.
                let owner = try db.query("SELECT project_id FROM sessions WHERE session_key=?", [.text(e.sessionKey)]).first
                let suffixed = e.sessionKey + "#" + e.projectId
                let sessionKey: String
                if let owner { sessionKey = owner.str("project_id") == e.projectId ? e.sessionKey : suffixed }
                else { sessionKey = try db.query("SELECT 1 FROM sessions WHERE session_key=?", [.text(suffixed)]).isEmpty ? e.sessionKey : suffixed }
                let ts = ISOTime.string(e.timestamp)
                try db.run("INSERT OR IGNORE INTO projects(project_id, root_path, created_at) VALUES (?,?,?)",
                           [.text(e.projectId), .text(e.projectRoot), .text(ts)])
                try db.run("""
                    INSERT OR IGNORE INTO sessions(session_key, agent_type, session_id, project_id, started_at)
                    VALUES (?,?,?,?,?)
                    """, [.text(sessionKey), .text(e.agentType.rawValue), .text(e.sessionId), .text(e.projectId), .text(ts)])
                if e.eventType == .orchestratorLinked {
                    guard e.origin == .paseoSnapshot || e.origin == .devMock, e.agentType != .paseo,
                          let id = e.providerKeys["paseo_id"], CommonEvent.safeIdentifier(id),
                          SecretScanner.redact(id).count == 0 else { throw CocoaError(.coderInvalidValue) }
                    let link: [SQLValue] = [.text(sessionKey), .text(id), .text(e.origin.rawValue)]
                    let inserted = try db.run("""
                        INSERT OR IGNORE INTO paseo_links(session_key,paseo_id,origin,last_received) VALUES (?,?,?,?)
                        """, link + [.text(ts)])
                    if inserted == 0 {
                        try db.run("""
                            UPDATE paseo_links SET last_received=? WHERE session_key=? AND paseo_id=? AND origin=?
                            AND (last_received IS NULL OR last_received<?)
                            """, [.text(ts)] + link + [.text(ts)])
                    }
                    return inserted == 1
                }
                if e.eventType == .statusObserved {
                    // Status view only: one enumerated value on the session row. No ledger row, stone or snap range.
                    guard let raw = e.payload["observed_status"], let status = SessionStatus(rawValue: raw),
                          Set(e.payload.keys) == ["observed_status"] else { throw CocoaError(.coderInvalidValue) }
                    _ = status // validated above; the update itself is in applyStatus
                    if let id = e.providerKeys["paseo_id"] { try linkPaseo(sessionKey: sessionKey, paseoId: id, event: e) }
                    return try applyStatus(e, to: sessionKey)
                }
                // A hook running inside a Paseo agent reports PASEO_AGENT_ID: remember the link (no status change).
                if e.origin != .paseoSnapshot, let id = e.providerKeys["paseo_id"] {
                    try linkPaseo(sessionKey: sessionKey, paseoId: id, event: e)
                }
                let json = String(decoding: try Spool.encoder.encode(e), as: UTF8.self)
                let inserted = try db.run("""
                    INSERT OR IGNORE INTO events(delivery_id, session_key, agent_id, project_id, event_type, ts, origin, event_json, payload_hash)
                    VALUES (?,?,?,?,?,?,?,?,?)
                    """, [.text(e.deliveryId), .text(sessionKey), .text(e.agentId), .text(e.projectId),
                          .text(e.eventType.rawValue), .text(ts), .text(e.origin.rawValue), .text(json), .text(e.payloadHash)])
                guard inserted == 1 else { return false }
                guard let seq = try db.query("SELECT seq FROM events WHERE delivery_id=?", [.text(e.deliveryId)]).first?.int("seq") else {
                    throw CocoaError(.coderInvalidValue)
                }
                try indexStones(event: e, seq: seq)
                try markDuplicateCandidate(e, sessionKey: sessionKey)
                try db.run("UPDATE sessions SET last_event_at = max(coalesce(last_event_at,''), ?) WHERE session_key = ?",
                           [.text(ts), .text(sessionKey)])
                if let status = SessionStatus.derived(from: e.eventType) {
                    // Never regress: an older event (by timestamp) does not override newer status.
                    try db.run("""
                        UPDATE sessions SET status = ?, status_ts = ?
                        WHERE session_key = ? AND (status_ts IS NULL OR status_ts < ? OR (status_ts = ? AND
                          CASE status WHEN 'completed' THEN 4 WHEN 'waiting_input' THEN 3 WHEN 'running' THEN 2 ELSE 1 END <= ?))
                        """, [.text(status.rawValue), .text(ts), .text(sessionKey), .text(ts), .text(ts),
                                  .int(status == .completed ? 4 : status == .waitingInput ? 3 : status == .running ? 2 : 1)])
                }
                return true
            }
        }
    }

    /// Link label: snapshot/mock origins keep their name; a hook's inherited PASEO_AGENT_ID is "hook_env".
    private func linkPaseo(sessionKey: String, paseoId id: String, event e: CommonEvent) throws {
        guard e.agentType != .paseo, CommonEvent.safeIdentifier(id), SecretScanner.redact(id).count == 0 else {
            throw CocoaError(.coderInvalidValue)
        }
        let label = e.origin == .hook ? "hook_env" : e.origin.rawValue
        try db.run("""
            INSERT INTO paseo_links(session_key,paseo_id,origin,last_received) VALUES (?,?,?,?)
            ON CONFLICT(session_key,paseo_id,origin) DO UPDATE SET last_received=excluded.last_received
            WHERE last_received IS NULL OR last_received<excluded.last_received
            """, [.text(sessionKey), .text(id), .text(label), .text(ISOTime.string(e.timestamp))])
    }

    /// The native (non-placeholder) session of the same provider that reported this Paseo agent id.
    /// Exactly one is required: a nested session started inside the agent (e.g. `claude -p` run by a Paseo
    /// Claude agent) inherits the same PASEO_AGENT_ID, and guessing which one is the agent would invent a relation.
    func nativeSession(paseoId: String, agent: AgentType, project: String) throws -> String? {
        let rows = try db.query("""
            SELECT DISTINCT l.session_key FROM paseo_links l JOIN sessions s ON s.session_key=l.session_key
            WHERE l.paseo_id=? AND s.agent_type=? AND s.project_id=? AND s.session_id NOT LIKE ?
            """, [.text(paseoId), .text(agent.rawValue), .text(project), .text(PaseoLink.placeholderPrefix + "%")])
        return rows.count == 1 ? rows[0].str("session_key") : nil
    }

    /// Status-only update. Older observations never overwrite a newer status (out-of-order delivery).
    private func applyStatus(_ e: CommonEvent, to sessionKey: String) throws -> Bool {
        guard let raw = e.payload["observed_status"], let status = SessionStatus(rawValue: raw) else { throw CocoaError(.coderInvalidValue) }
        let ts = ISOTime.string(e.timestamp)
        if e.origin == .devMock {
            try db.run("UPDATE sessions SET mock_status=1 WHERE session_key=?", [.text(sessionKey)])
        }
        try db.run("UPDATE sessions SET last_event_at = max(coalesce(last_event_at,''), ?) WHERE session_key = ?",
                   [.text(ts), .text(sessionKey)])
        return try db.run("""
            UPDATE sessions SET status=?, status_ts=? WHERE session_key=? AND (status_ts IS NULL OR status_ts<=?)
              AND NOT (status=? AND status_ts=?)
            """, [.text(status.rawValue), .text(ts), .text(sessionKey), .text(ts), .text(status.rawValue), .text(ts)]) == 1
    }

    /// Logical duplicate candidates: same session/agent/type/payload AND same provider key. Nothing is deleted.
    private func markDuplicateCandidate(_ e: CommonEvent, sessionKey: String) throws {
        guard let (k, v) = ["tool_use_id", "prompt_id", "turn_id"].lazy.compactMap({ key in e.providerKeys[key].map { (key, $0) } }).first
        else { return }
        let rows = try db.query("""
            SELECT delivery_id, dup_group_id, event_json FROM events
            WHERE session_key = ? AND agent_id = ? AND event_type = ? AND payload_hash = ? AND delivery_id != ?
            """, [.text(sessionKey), .text(e.agentId), .text(e.eventType.rawValue), .text(e.payloadHash), .text(e.deliveryId)])
        for row in rows {
            guard let json = row.str("event_json"),
                  let other = try? Spool.decoder.decode(CommonEvent.self, from: Data(json.utf8)),
                  other.providerKeys[k] == v else { continue }
            let group = row.str("dup_group_id") ?? "g_" + String(Hashing.sha256Hex(row.str("delivery_id")!).prefix(12))
            try db.run("UPDATE events SET dup_group_id = ?, dup_status = 'candidate' WHERE delivery_id IN (?, ?)",
                       [.text(group), .text(row.str("delivery_id")!), .text(e.deliveryId)])
            return
        }
    }

    func decodeEvents(_ rows: [[String: SQLValue]], history: SnapHistory? = nil) throws -> [StoredEvent] {
        try rows.map { r in
            guard let json = r.str("event_json"), let seq = r.int("seq"), let key = r.str("session_key") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let e = try history?.decode(json, seq: seq) ?? Spool.decoder.decode(CommonEvent.self, from: Data(json.utf8))
            guard e.deliveryId == r.str("delivery_id"), e.projectId == r.str("project_id"),
                  key == e.sessionKey || key == e.sessionKey + "#" + e.projectId else { throw CocoaError(.fileReadCorruptFile) }
            return StoredEvent(sessionKey: key, seq: seq, event: EditCapture.sanitized(e), dupGroupId: r.str("dup_group_id"), dupStatus: r.str("dup_status") ?? "none")
        }
    }

    public func events(session: String, after: Int64, upTo: Int64 = .max) throws -> [StoredEvent] {
        try events(session: session, after: after, upTo: upTo, history: nil)
    }

    func events(session: String, after: Int64, upTo: Int64, history: SnapHistory?) throws -> [StoredEvent] {
        try locked {
            try decodeEvents(db.query("SELECT seq,session_key,delivery_id,project_id,event_json,dup_group_id,dup_status FROM events WHERE session_key = ? AND seq > ? AND seq <= ? ORDER BY seq",
                                      [.text(session), .int(after), .int(upTo)]), history: history)
        }
    }

    public func allEvents(project: String, upTo: Int64 = .max) throws -> [StoredEvent] {
        try locked {
            try decodeEvents(db.query("SELECT * FROM events WHERE project_id = ? AND seq <= ? ORDER BY seq",
                                      [.text(project), .int(upTo)]))
        }
    }

    public func eventCount() throws -> Int { Int(try db.query("SELECT count(*) AS n FROM events").first?.int("n") ?? 0) }

    public func eventExists(deliveryId: String) throws -> Bool {
        try !db.query("SELECT 1 FROM events WHERE delivery_id = ?", [.text(deliveryId)]).isEmpty
    }

    // MARK: sessions

    /// Removes a session from the list without deleting anything: the ledger, snapshots and the wiki stay.
    /// The row comes back by itself when the session records something new or its status changes
    /// (Paseo repeats an unchanged status every poll, so a repeat alone does not bring it back, and neither does
    /// "unknown", which only means the agent left the Paseo list).
    public func hideSession(_ sessionKey: String) throws {
        try locked {
            let changed = try db.run("""
                UPDATE sessions SET hidden_status=status,
                  hidden_seq=(SELECT coalesce(max(seq),0) FROM events e WHERE e.session_key=sessions.session_key)
                WHERE session_key=?
                """, [.text(sessionKey)])
            guard changed == 1 else { throw CocoaError(.fileNoSuchFile) }
        }
    }

    public func sessions() throws -> [SessionInfo] {
        try locked {
            let rows = try db.query("""
                SELECT s.*, s.rowid AS session_number, p.root_path,
                  EXISTS (SELECT 1 FROM paseo_links l WHERE l.session_key=s.session_key) AS via_paseo,
                  EXISTS (SELECT 1 FROM paseo_links l WHERE l.session_key=s.session_key AND l.origin='dev_mock') AS mock_link,
                  coalesce(s.mock_status,0) AS mock_status,
                  (SELECT count(*) FROM events e WHERE e.session_key = s.session_key AND e.seq > s.last_snapped_seq) AS unsnapped,
                  (SELECT count(*) FROM events e WHERE e.session_key = s.session_key AND e.seq > s.last_snapped_seq
                     AND e.event_type IN ('prompt.submitted','tool.completed','tool.failed','turn.stopped')) AS unsnapped_content,
                  EXISTS (SELECT 1 FROM events e WHERE e.session_key = s.session_key AND e.origin = 'dev_mock') AS mocks,
                  (SELECT event_json FROM events e WHERE e.session_key = s.session_key AND e.event_type = 'prompt.submitted'
                     ORDER BY e.ts DESC, e.seq DESC LIMIT 1) AS last_prompt_json
                FROM sessions s JOIN projects p ON p.project_id = s.project_id
                WHERE NOT (s.hidden_seq IS NOT NULL AND (s.hidden_status IS s.status OR s.status='unknown') AND s.hidden_seq >=
                    (SELECT coalesce(max(seq),0) FROM events e WHERE e.session_key=s.session_key))
                  AND NOT (s.session_id LIKE ? AND (
                  SELECT count(DISTINCT b.session_key) FROM paseo_links a JOIN paseo_links b ON b.paseo_id=a.paseo_id AND b.session_key!=a.session_key
                  JOIN sessions n ON n.session_key=b.session_key
                  WHERE a.session_key=s.session_key AND n.project_id=s.project_id AND n.agent_type=s.agent_type AND n.session_id NOT LIKE ?) = 1)
                ORDER BY s.last_event_at DESC
                """, [.text(PaseoLink.placeholderPrefix + "%"), .text(PaseoLink.placeholderPrefix + "%")])
            return rows.map { r in
                var prompt: String?
                if let j = r.str("last_prompt_json"), let e = try? Spool.decoder.decode(CommonEvent.self, from: Data(j.utf8)) {
                    prompt = e.payload["text"]
                }
                return SessionInfo(number: r.int("session_number") ?? 0, sessionKey: r.str("session_key")!, agentType: AgentType(rawValue: r.str("agent_type")!) ?? .codex,
                                   sessionId: r.str("session_id")!, projectId: r.str("project_id")!, projectRoot: r.str("root_path")!,
                                   status: SessionStatus(rawValue: r.str("status") ?? "") ?? .unknown,
                                   lastEventAt: r.str("last_event_at").flatMap(ISOTime.date), lastPrompt: prompt,
                                   unsnappedCount: Int(r.int("unsnapped") ?? 0), unsnappedContent: Int(r.int("unsnapped_content") ?? 0),
                                   viaPaseo: r.int("via_paseo") == 1,
                                   hasMockEvents: (r.int("mocks") ?? 0) > 0 || r.int("mock_link") == 1 || r.int("mock_status") == 1,
                                   contextUsage: nil)
            }
        }
    }

    public func watermark(session: String) throws -> Int64 {
        try db.query("SELECT last_snapped_seq AS w FROM sessions WHERE session_key = ?", [.text(session)]).first?.int("w") ?? 0
    }

    public func maxSeq(session: String) throws -> Int64 {
        try db.query("SELECT coalesce(max(seq),0) AS m FROM events WHERE session_key = ?", [.text(session)]).first?.int("m") ?? 0
    }

    public func sessionKeys(project: String) throws -> [String] {
        try db.query("SELECT session_key FROM sessions WHERE project_id = ? ORDER BY session_key", [.text(project)]).compactMap { $0.str("session_key") }
    }

    public func project(_ id: String) throws -> (root: String, slug: String?)? {
        guard let r = try db.query("SELECT root_path, slug FROM projects WHERE project_id = ?", [.text(id)]).first else { return nil }
        return (r.str("root_path")!, r.str("slug"))
    }

    public func projectSlugs() throws -> [(id: String, slug: String, root: String)] {
        try db.query("SELECT project_id, slug, root_path FROM projects WHERE slug IS NOT NULL ORDER BY slug").map {
            ($0.str("project_id")!, $0.str("slug")!, $0.str("root_path")!)
        }
    }

    /// Compared as text, not as bytes: a page name stored decomposed (older versions, Hangul) and the same name
    /// composed are one name to the file system and to a reader.
    public func slugTaken(_ slug: String) throws -> Bool {
        try db.query("SELECT slug FROM projects WHERE slug IS NOT NULL").contains { $0.str("slug") == slug }
    }
}
