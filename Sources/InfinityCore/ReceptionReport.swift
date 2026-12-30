import Foundation

/// On-demand diagnostic for the app settings and CLI. Only the ledger provides project attribution.
public struct ReceptionReport {
    public struct Receipt {
        public let project: String
        public let provider: AgentType
        public let origin: EventOrigin
        public let lastReceived: Date?
        /// False when nothing but session start/end has arrived since the latest session start: the agent is running
        /// but its other hooks are not (or the session has not been given a request yet).
        public var activity = true

        /// Codex trusts each hook separately; with only SessionStart trusted nothing else is delivered.
        public var silentHint: String? {
            guard !activity, origin == .hook, provider != .paseo else { return nil }
            // Codex asks at start-up ("Hooks need review") when hooks are new or changed; the same list is under /hooks.
            let advice = provider == .codex
                ? "Codex의 /hooks에서 이 프로젝트의 명령과 신뢰 여부를 검토하세요"
                : "훅 설치 상태를 확인하세요"
            return "\(provider.title) · 세션 시작만 들어옴 · 요청을 보낸 뒤에도 그대로면 \(advice)"
        }

        public var label: String {
            let source = origin == .devMock ? "개발용 예시(MOCK)" : "일반 입력"
            let time = lastReceived?.formatted(date: .numeric, time: .standard) ?? "시각 미기록"
            return "\(provider.title) · \(source) · \(time)"
        }
    }

    public let receipts: [Receipt]
    public let ledgerUnavailable: Bool
    public let drops: [String]
    public let pending: Int

    /// Project-level evidence only. A session list or a MOCK receipt cannot
    /// establish that a real Codex work hook was trusted.
    public func codexStatus(for root: String) -> String {
        guard !ledgerUnavailable else { return "Codex · 수신 원장 조회 실패" }
        let id = ProjectIdentity.projectId(root: root)
        let hook = receipts.first { $0.project == id && $0.provider == .codex && $0.origin == .hook }
        if hook?.activity == true { return "Codex · 작업 이벤트 수신 이력 있음" }
        if hook != nil { return "Codex · 세션 시작만 수신" }
        return "Codex · 작업 이벤트 수신 미확인"
    }

    public func lines(for root: String) -> [String] {
        guard !ledgerUnavailable else { return ["수신 원장 조회 실패"] }
        let project = ProjectIdentity.projectId(root: root)
        let observed = receipts.filter { $0.project == project }
        guard !observed.isEmpty else { return ["수신 기록 없음"] }
        let providers = Set(observed.map(\.provider))
        let missing = AgentType.allCases.filter { !providers.contains($0) }.map(\.title).sorted()
        var lines = observed.map(\.label) + observed.compactMap(\.silentHint)
        if !missing.isEmpty { lines.append("수신 기록 없음 · " + missing.joined(separator: ", ")) }
        return lines
    }

    public static func load(paths: RuntimePaths) -> Self {
        let url = paths.brain.appendingPathComponent("memory.db")
        var receipts: [Receipt] = []
        var unavailable = false
        var info = stat()
        if lstat(url.path, &info) == 0 {
            do { receipts = try readReceipts(SQLiteDB(path: url.path, readOnly: true)) }
            catch { unavailable = true }
        } else { unavailable = errno != ENOENT }
        let drops: [String]
        do { drops = try readDrops(paths.support.appendingPathComponent("drops.log")) }
        catch { drops = ["거절 기록 조회 실패"] }
        return Self(receipts: receipts, ledgerUnavailable: unavailable, drops: drops, pending: paths.spool.pending().count)
    }

    static func readReceipts(_ db: SQLiteDB) throws -> [Receipt] {
        let columns = try db.query("PRAGMA table_info(paseo_links)")
        let last = columns.contains { $0.str("name") == "last_received" } ? "MAX(l.last_received)" : "NULL"
        var sql = """
            SELECT e.project_id, s.agent_type AS provider, e.origin, MAX(e.ts) AS received,
                   coalesce(MAX(CASE WHEN e.event_type NOT IN ('session.started','session.ended') THEN e.ts END)
                            >= coalesce(MAX(CASE WHEN e.event_type='session.started' THEN e.ts END), ''), 0) AS activity
            FROM events e JOIN sessions s USING(session_key) GROUP BY e.project_id, s.agent_type, e.origin
            """
        if !columns.isEmpty {
            sql += """

                 UNION ALL
                 SELECT s.project_id, 'paseo' AS provider,
                        CASE l.origin WHEN 'hook_env' THEN 'hook' ELSE l.origin END AS origin, \(last) AS received, 1 AS activity
                 FROM paseo_links l JOIN sessions s USING(session_key) GROUP BY s.project_id, 3
                """
        }
        return try db.query(sql + " ORDER BY project_id,provider,origin").map { row in
            guard let project = row.str("project_id"), let agent = AgentType(rawValue: row.str("provider") ?? ""),
                  let origin = EventOrigin(rawValue: row.str("origin") ?? "") else { throw CocoaError(.fileReadCorruptFile) }
            return Receipt(project: project, provider: agent, origin: origin, lastReceived: row.str("received").flatMap(ISOTime.date),
                           activity: row.int("activity") != 0)
        }
    }

    private static func readDrops(_ url: URL) throws -> [String] {
        let lock = open(url.appendingPathExtension("lock").path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if lock < 0, errno != ENOENT { throw CocoaError(.fileReadNoPermission) }
        defer { if lock >= 0 { close(lock) } }
        if lock >= 0, flock(lock, LOCK_SH) != 0 { throw CocoaError(.fileLocking) }
        var counts: [String: Int] = [:]
        for file in [url.appendingPathExtension("1"), url] {
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if fd < 0, errno == ENOENT { continue }
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  info.st_size <= 1_001_024 else { throw CocoaError(.fileReadCorruptFile) }
            let data = try handle.readToEnd() ?? Data()
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let fields = line.split(separator: " ")
                guard fields.count == 3 || fields.count == 4, let reason = DropReason(rawValue: String(fields[2])),
                      fields[1] == "-" || AgentType(rawValue: String(fields[1])) != nil else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let source: String
                switch fields.count == 4 ? fields[3] : nil {
                case "mock": source = "개발용 예시(MOCK)"
                case "ingest": source = "일반 입력"
                case nil: source = "이전 기록 · 입력 구분 없음"
                default: throw CocoaError(.fileReadCorruptFile)
                }
                let provider = AgentType(rawValue: String(fields[1]))?.title ?? "공급자 미식별"
                counts["\(provider) · \(source) · \(reason.title)", default: 0] += 1
            }
        }
        return counts.isEmpty ? ["거절 기록 없음"] : counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)건" }
    }
}

private extension DropReason {
    var title: String {
        switch self {
        case .ignoredObservation: return "수집 대상 외 관측"
        case .noPolicy: return "정책 없음 또는 읽기 실패"
        case .paused: return "수집 일시정지"
        case .projectNotAllowed: return "프로젝트 미허용"
        case .sessionNotAllowed: return "세션 미허용"
        case .parseError: return "입력 형식 오류"
        case .unidentified: return "식별 정보 누락 또는 오류"
        case .oversize: return "입력 크기 초과"
        case .unknownEvent: return "미지원 이벤트"
        case .internalError: return "입력 처리 실패"
        case .spoolFull: return "대기 파일 한도 초과(앱을 실행하면 비워집니다)"
        }
    }
}
