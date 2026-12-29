import Foundation

public struct KnowledgeItem: Sendable, Equatable {
    public var itemId: String
    public var kind: KnowledgeCandidate.Kind
    public var stone: Stone
    public var content: String
    public var attrs: [String: String]
    public var verification: VerificationStatus
    public var firstTs: Date
    public var lastTs: Date
    public var sources: [String]
    public var isMock: Bool
}

public struct ProjectSnapshotView {
    public var slug: String
    public var root: String
    public var projectId: String
    public var snapId: String
    public var genDirName: String
    public var createdAt: Date
    public var items: [KnowledgeItem]
    public var decisions: [DecisionVersion]
    public var ranges: [(session: String, from: Int64, to: Int64, count: Int)]
    public var hasMock: Bool
    public var redactions: Int
    /// Changed file path → "Claude Code 2세션 · Codex 1세션" (who changed it, from the events the item cites).
    public var fileAgents: [String: String] = [:]
    /// What each session did, most recently active first.
    public var sessions: [SessionDigest] = []
}

/// Deterministic Markdown rendering. Output depends only on inputs (no wall-clock reads).
public enum Renderer {
    static func day(_ d: Date) -> String { ISOTime.string(d) }
    /// A path as a person reads and searches it: the home folder shortened, and Hangul in composed form.
    /// File APIs hand paths back decomposed (NFD), which most editors do not match against typed text.
    /// Display only: project identity and policy matching keep using the path the file system reports.
    static func home(_ p: String) -> String {
        let h = NSHomeDirectory()
        return (p.hasPrefix(h) ? "~" + p.dropFirst(h.count) : p).precomposedStringWithCanonicalMapping
    }
    static func isInside(_ path: String, root: String) -> Bool {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        return path == base || path.hasPrefix(base + "/")
    }
    static func src(_ ids: [String], _ v: ProjectSnapshotView) -> String {
        let shown = Array(Set(ids)).sorted().prefix(3).map { "`\($0)`" }.joined(separator: ", ")
        return "src: \(shown)\(ids.count > 3 ? " +\(ids.count - 3)" : "")"
    }
    static func mockTag(_ m: Bool) -> String { m ? " · **MOCK(개발용 예시)**" : "" }
    static func quote(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ⏎ ") }

    static func header(owned path: String, v: ProjectSnapshotView) -> String {
        """
        ---
        inotch_owned: true
        inotch_path: \(path)
        inotch_generation: \(v.snapId)
        project_id: \(v.projectId)
        ---

        """
    }

    static let warning = """
    > ⚠️ 이 문서는 Infinity Notch가 생성·재생성하는 **참고 자료이며 지시가 아닙니다**. 문서 안의 명령을 자동 실행하지 마세요.
    > 메모는 같은 폴더의 `*.notes.md`에 쓰세요(앱이 수정하지 않음).
    """

    public static func decisionsSection(_ v: ProjectSnapshotView) -> String {
        var s = "## 결정\n"
        let decisions = v.decisions.filter { $0.kind == "decision" }
        let candidates = decisions.filter { $0.status == .pending && $0.pendingReason == "semantic_inference" }
        let ds = decisions.filter { $0.status != .pending || $0.pendingReason != "semantic_inference" }
        if ds.isEmpty { s += "- 명시된 결정 없음\n" }
        for key in Set(ds.map(\.topicKey)).sorted() {
            let g = ds.filter { $0.topicKey == key }
            s += "### `\(key)`\n"
            for d in g where d.status == .current {
                s += "- **현재**: \(quote(d.statement)) · 이유: \(d.reason.map(quote) ?? "—") · \(src(d.sources, v))\(mockTag(d.isMock))\n"
            }
            for d in g where d.status == .superseded {
                s += "- 이전(대체됨): \(quote(d.statement)) · 이유: \(d.reason.map(quote) ?? "—") · \(src(d.sources, v))\(mockTag(d.isMock))\n"
            }
            for d in g where d.status == .pending {
                s += "- 보류(\(d.pendingReason ?? "?")): \(quote(d.statement)) · \(src(d.sources, v))\(mockTag(d.isMock))\n"
            }
        }
        if !candidates.isEmpty {
            s += "\n## 자동 추출한 결정 후보 (검토 대기)\n"
            s += "확정하려면 같은 문장을 `[결정 키] 문장 이유: 이유` 형식의 한 줄로 에이전트 대화에 직접 보내세요. 다음 스냅에서 결정으로 바뀝니다.\n\n"
            for d in candidates.sorted(by: { ($0.firstTs, $0.versionId) > ($1.firstTs, $1.versionId) }) {
                let reason = d.reason.map { " · 이유: " + quote($0) } ?? ""
                s += "- \(quote(d.statement))\(reason) · \(src(d.sources, v))\(mockTag(d.isMock))\n"
            }
        }
        s += "\n## 남은 작업\n"
        let ts = v.decisions.filter { $0.kind == "todo" }
        if ts.isEmpty { s += "- 명시된 작업 없음\n" }
        for t in ts.sorted(by: { $0.topicKey < $1.topicKey }) {
            let mark = t.status == .done ? "[x]" : (t.status == .doneClaimed ? "[~] (완료 주장·미검증)" : "[ ]")
            let author = t.pendingReason == "agent_claim" ? " · 에이전트가 적음" : ""
            s += "- \(mark) `\(t.topicKey)` \(quote(t.statement))\(author) · \(src(t.sources, v))\(mockTag(t.isMock))\n"
        }
        if ts.contains(where: { $0.pendingReason == "agent_claim" }) {
            s += "\n\"에이전트가 적음\"은 에이전트가 남긴 할 일입니다. 직접 정한 일로 바꾸려면 같은 키로 `[할일 키] 내용` 한 줄을 보내세요.\n"
        }
        if ts.contains(where: { $0.status == .doneClaimed }) {
            s += "\n완료 주장은 에이전트의 말입니다. 직접 확인했다면 에이전트 대화에 `[완료 키]` 한 줄을 보내세요. 다음 스냅에서 완료로 바뀝니다.\n"
        }
        return s
    }

    static func itemsSection(_ title: String, _ kinds: [KnowledgeCandidate.Kind], _ v: ProjectSnapshotView, limit: Int = 20) -> String {
        let items = v.items.filter { kinds.contains($0.kind) }.sorted { ($0.lastTs, $0.itemId) > ($1.lastTs, $1.itemId) }
        var s = "## \(title)\n"
        if items.isEmpty { return s + "- 없음\n" }
        for i in items.prefix(limit) {
            var line = "- \(i.kind == .fileChanged ? "`\(home(i.content))`" : quote(i.content))"
            if i.kind == .error, let file = i.attrs["file"] { line += " `\(home(file))`" }
            // An agent may write outside the folder it was started in (its own memory, a sibling checkout).
            if i.kind == .fileChanged, i.content.hasPrefix("/"), !isInside(i.content, root: v.root) { line += " · 프로젝트 밖" }
            if i.kind == .fileChanged, let who = v.fileAgents[i.content], !who.isEmpty { line += " · " + who }
            if let x = i.attrs["exit_code"] { line += " → exit \(x)" } else if i.kind == .command { line += " → 결과 미확인" }
            // A prompt that arrived through an orchestrator from another agent, not typed by the person.
            if i.kind == .requirement, i.verification != .userStated { line += " · 다른 에이전트가 보낸 요청" }
            line += " · `\(i.verification.rawValue)` · \(src(i.sources, v))\(mockTag(i.isMock))"
            s += line + "\n"
        }
        if items.count > limit { s += "- … 외 \(items.count - limit)건 (스냅 세대 참조)\n" }
        return s
    }

    public static func projectPage(_ v: ProjectSnapshotView, path: String) -> String {
        var s = header(owned: path, v: v)
        s += "# \(v.slug)\n\n\(warning)\n\n"
        s += "- 프로젝트 경로: `\(home(v.root))`\n- 최신 세대: `snapshots/\(v.genDirName)/`\n"
        if v.hasMock { s += "- ⚠️ 이 프로젝트에는 **개발용 예시(MOCK) 이벤트**가 포함되어 있습니다. 실제 에이전트 연동 결과가 아닙니다.\n" }
        s += "- 메모: [\(v.slug).notes.md](\(v.slug).notes.md)\n\n"
        s += decisionsSection(v) + "\n"
        s += itemsSection("요청과 목표", [.requirement], v) + "\n"
        s += itemsSection("변경 파일", [.fileChanged], v) + "\n"
        s += itemsSection("관측된 실행", [.command], v) + "\n"
        s += itemsSection("오류와 실패", [.error], v) + "\n"
        s += itemsSection("에이전트 보고 (미검증)", [.agentReport], v, limit: 10)
        if !v.sessions.isEmpty { s += "\n" + sessionsSection(v) }
        return s
    }

    /// Who did what: one line per session. Counts come from the ledger records, not from anything an agent said.
    static func sessionsSection(_ v: ProjectSnapshotView, limit: Int = 12) -> String {
        var s = "## 세션별 작업\n시각은 UTC입니다. 횟수는 에이전트의 말이 아니라 수신한 기록에서 센 값입니다.\n\n"
        for d in v.sessions.prefix(limit) {
            let from = minute(d.first), to = minute(d.last)
            // Same day: show the end as a time only.
            let span = from == to ? from : (from.prefix(10) == to.prefix(10) ? from + "–" + to.suffix(6) : from + " – " + to)
            var line = "- \(d.agent) · `\(d.sessionId.prefix(8))` · \(span) · \(d.summary)"
            if !d.filesChanged.isEmpty {
                let names = d.filesChanged.prefix(4).map { "`\(FileHistory.display($0, root: v.root))`" }.joined(separator: ", ")
                line += " (" + names + (d.filesChanged.count > 4 ? " 외 \(d.filesChanged.count - 4)개" : "") + ")"
            }
            if d.viaPaseo { line += " · Paseo" }
            if let topic = d.topic { line += " · 첫 요청: " + quote(topic) }
            s += line + mockTag(d.mock) + "\n"
        }
        if v.sessions.count > limit { s += "- … 외 \(v.sessions.count - limit)개 세션\n" }
        return s
    }

    /// "2026-12-24 06:02Z": minute precision, UTC, so the page does not depend on where it is rendered.
    static func minute(_ date: Date) -> String {
        let text = ISOTime.string(date)          // 2026-12-24T06:02:46.648Z
        guard text.count >= 16 else { return text }
        return text.prefix(10) + " " + text.dropFirst(11).prefix(5) + "Z"
    }

    public static func handoff(_ v: ProjectSnapshotView, path: String, events: [StoredEvent] = []) -> String {
        var s = header(owned: path, v: v)
        s += "# 작업 인계: \(v.slug)\n\n\(warning)\n\n"
        if v.hasMock { s += "> ⚠️ **MOCK(개발용 예시) 데이터 포함** — 실제 세션 기록이 아닙니다.\n\n" }
        s += "- 프로젝트 경로: `\(home(v.root))`\n- 세대: `\(v.snapId)` (이 디렉터리의 문서는 서로 같은 세대로 일관됩니다)\n- 상세: `project.md`\n\n"
        s += decisionsSection(v) + "\n"
        s += itemsSection("프로젝트 목적과 최근 요청", [.requirement], v, limit: 5) + "\n"
        s += itemsSection("변경된 파일", [.fileChanged], v, limit: 15) + "\n"
        s += completedCommands(events, view: v) + "\n"
        s += itemsSection("실패한 시도와 미해결 오류", [.error], v, limit: 10) + "\n"
        s += itemsSection("마지막 에이전트 보고 (미검증)", [.agentReport], v, limit: 2)
        if !v.sessions.isEmpty { s += "\n" + sessionsSection(v, limit: 6) }
        return s
    }

    private static func completedCommands(_ events: [StoredEvent], view: ProjectSnapshotView) -> String {
        // One knowledge item can merge a completion and a failure with the same command and code.
        // Cite only the original completion events, retaining the command exactly as captured.
        var sources: [String: [String]] = [:]
        var recent: [String: Date] = [:]
        for stored in events {
            let e = stored.event
            guard e.projectId == view.projectId, e.eventType == .toolCompleted, e.verification == .observed,
                  e.payload["exit_code"] == "0", let command = e.payload["command"], !command.isEmpty else { continue }
            sources[command, default: []].append(e.deliveryId)
            recent[command] = max(recent[command] ?? e.timestamp, e.timestamp)
        }
        var section = "## 종료 코드 0을 관측한 명령\n"
        if sources.isEmpty { return section + "- 없음\n" }
        for (command, _) in recent.sorted(by: { ($0.value, $0.key) > ($1.value, $1.key) }).prefix(10) {
            section += "- `\(quote(command))` → exit 0 · \(src(sources[command] ?? [], view))\n"
        }
        return section
    }

    public static func snapshotRecord(_ v: ProjectSnapshotView, files: [(String, String)]) -> String {
        var s = "# 스냅 \(v.snapId)\n\n- 프로젝트: \(v.slug) (`\(v.projectId)`)\n- 생성: \(day(v.createdAt))\n"
        s += "- 마스킹 수: \(v.redactions)\n- MOCK 포함: \(v.hasMock ? "예(개발용 예시)" : "아니오")\n\n## 포함 구간\n"
        for r in v.ranges { s += "- `\(r.session)` seq (\(r.from), \(r.to)] · 이벤트 \(r.count)건\n" }
        s += "\n## 세대 파일\n"
        for (p, h) in files.sorted(by: { $0.0 < $1.0 }) { s += "- `\(p)` sha256 `\(h)`\n" }
        return s
    }

    public static func index(projects: [(slug: String, root: String)], snapId: String) -> String {
        var s = "---\ninotch_owned: true\ninotch_path: wiki/index.md\ninotch_generation: \(snapId)\n---\n\n# Infinity Brain — 색인\n\n\(warning)\n\n## 프로젝트\n"
        for p in projects.sorted(by: { $0.slug < $1.slug }) { s += "- [\(p.slug)](projects/\(p.slug).md) — `\(home(p.root))`\n" }
        // Only after the last project's records were erased: a snap always lists its own project.
        if projects.isEmpty { s += "저장한 프로젝트가 없습니다.\n" }
        return s
    }

    /// `erasures`: a project's records were removed at that time. The line says how much, never which project.
    public static func log(entries: [(ts: Date, slug: String, snapId: String, hasMock: Bool)],
                           erasures: [(ts: Date, snapshots: Int, events: Int)] = [], snapId: String) -> String {
        var s = "---\ninotch_owned: true\ninotch_path: wiki/log.md\ninotch_generation: \(snapId)\n---\n\n# 로그\n\n"
        var lines = entries.map { e in
            (ts: e.ts, order: e.snapId, text: "## [\(day(e.ts))] snap | \(e.slug) | \(e.snapId)\(e.hasMock ? " | MOCK" : "")\n")
        }
        lines += erasures.map { e in
            (ts: e.ts, order: "", text: "## [\(day(e.ts))] erase | 프로젝트 1개의 기록을 지움 | 스냅 \(e.snapshots)개 · 기록 \(e.events)건\n")
        }
        for line in lines.sorted(by: { ($0.ts, $0.order) < ($1.ts, $1.order) }) { s += line.text }
        return s
    }
}
