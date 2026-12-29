import Foundation

/// The one ontology of the brain: which kinds of objects exist, what is known about each, which relations may
/// connect which kinds, what a person can do with them, and the rules every recorded relation must satisfy.
///
/// It lists only what the app actually records. Relation types the product brief names but nothing produces yet
/// (uses, depends_on, contradicts, related_to) are left out rather than shown as if they were supported.
public enum Ontology {
    public static let version = 1

    public enum ObjectType: String, CaseIterable, Codable, Sendable {
        case project, agent, session, task, decision, artifact, evidence
    }

    public enum RelationType: String, CaseIterable, Codable, Sendable {
        case belongsTo = "belongs_to", performs, produces, references, validates, supersedes, delegatedTo = "delegated_to"
    }

    public struct ObjectInfo: Sendable {
        /// What the app calls it on screen.
        public let name: String
        public let meaning: String
        public let properties: [String]
        /// What a person can do with such an object in the app. Nothing here runs by itself.
        public let actions: [String]
    }

    public struct RelationInfo: Sendable {
        /// What the app calls it on screen.
        public let name: String
        public let meaning: String
        public let allowed: [Pair]
    }

    public struct Pair: Equatable, Sendable {
        public let from, to: ObjectType
    }

    public struct Rule: Sendable {
        public let id, text, check: String
    }

    public static func info(_ type: ObjectType) -> ObjectInfo {
        switch type {
        case .project: return .init(name: "프로젝트", meaning: "수집을 허용한 폴더 하나", properties: ["name", "path"],
                                    actions: ["스냅(프로젝트 전체)", "내보내기", "브레인 읽기 허용·철회", "연결 끊기"])
        case .agent: return .init(name: "에이전트", meaning: "세션을 실행한 에이전트(공급자) 또는 그것을 띄운 조율 도구", properties: ["provider"],
                                  actions: ["훅 설치·제거"])
        case .session: return .init(name: "세션", meaning: "에이전트의 대화 한 번", properties: ["agent", "from", "to", "requests", "tools", "failures"],
                                    actions: ["스냅", "인계 명령 복사", "목록에서 삭제(숨김)"])
        case .task: return .init(name: "할 일", meaning: "표식으로 남긴 할 일(에이전트가 적은 것은 pending_reason이 agent_claim)",
                                 properties: ["key", "statement", "status", "pending_reason"],
                                 actions: ["[완료 키]로 닫기"])
        case .decision: return .init(name: "결정", meaning: "이유와 함께 남긴 결정, 또는 검토를 기다리는 결정 후보",
                                     properties: ["key", "statement", "reason", "status", "pending_reason", "superseded_by"],
                                     actions: ["같은 키로 다시 말해 바꾸기", "후보를 확정 문구로 확정"])
        case .artifact: return .init(name: "바뀐 파일", meaning: "편집 도구로 바뀐 파일", properties: ["path", "changes", "outside_project"], actions: ["관계 그래프에서 바꾼 세션 보기"])
        case .evidence: return .init(name: "근거 기록", meaning: "관계의 근거가 되는 원본 기록 한 건", properties: ["kind", "at", "session", "exit_code"],
                                     actions: ["원문 보기"])
        }
    }

    public static func info(_ type: RelationType) -> RelationInfo {
        func pairs(_ list: [(ObjectType, ObjectType)]) -> [Pair] { list.map { Pair(from: $0.0, to: $0.1) } }
        switch type {
        case .belongsTo: return .init(name: "속한다", meaning: "~에 속한다", allowed: pairs([(.session, .project), (.task, .project), (.decision, .project),
                                                                        (.artifact, .project), (.evidence, .session)]))
        case .performs: return .init(name: "수행했다", meaning: "~를 수행했다", allowed: pairs([(.agent, .session)]))
        case .produces: return .init(name: "만들거나 바꿨다", meaning: "~를 만들거나 바꿨다", allowed: pairs([(.session, .artifact)]))
        case .references: return .init(name: "근거로 든다", meaning: "~를 근거로 든다", allowed: pairs([(.decision, .evidence), (.task, .evidence)]))
        case .validates: return .init(name: "뒷받침한다", meaning: "~를 뒷받침한다(종료 코드 0으로 끝난 실행)", allowed: pairs([(.evidence, .decision)]))
        case .supersedes: return .init(name: "대체했다", meaning: "~를 대체했다", allowed: pairs([(.decision, .decision)]))
        case .delegatedTo: return .init(name: "일을 맡겼다", meaning: "~에게 일을 맡겼다(조율 도구가 띄운 세션)", allowed: pairs([(.agent, .session)]))
        }
    }

    public static let notRecordedYet = ["uses", "depends_on", "contradicts", "related_to"]

    public static let rules: [Rule] = [
        .init(id: "endpoints_exist", text: "존재하지 않는 객체에 관계를 연결하지 않는다.", check: "관계의 양 끝 id가 객체 목록에 있어야 한다"),
        .init(id: "allowed_types", text: "허용되지 않은 객체 유형 사이의 관계를 만들지 않는다.", check: "관계 유형의 allowed 쌍에 (출발 유형, 도착 유형)이 있어야 한다"),
        .init(id: "evidence_required", text: "출처 없는 사실은 기록된 것으로 표시하지 않는다.", check: "status가 recorded인 관계는 evidence 객체를 하나 이상 가리켜야 한다"),
        .init(id: "success_needs_record", text: "실제 실행 기록 없이 성공을 기록하지 않는다.", check: "validates 관계의 출발 evidence는 exit_code가 0이어야 한다"),
        .init(id: "supersession_kept", text: "결정이 바뀌면 이전 결정을 지우지 않고 대체 관계로 남긴다.", check: "superseded_by가 있는 결정은 그 결정에서 오는 supersedes 관계가 있어야 한다"),
        .init(id: "unconfirmed_to_review", text: "확인되지 않은 것은 검토 대상으로 분류한다.", check: "검토 중인 객체에서 나가는 관계는 status가 review여야 한다"),
    ]

    // MARK: files (InfinityBrain/ontology/)

    static let fileNote = "# Infinity Notch가 쓰는 파일입니다. 앱이 다시 쓰므로 여기서 고쳐도 반영되지 않습니다.\n"

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public static var schemaYAML: String {
        var s = fileNote + "# 브레인에 있는 객체의 유형·속성·할 수 있는 일과, 관계 유형이 이을 수 있는 유형 쌍을 정의합니다.\n"
        s += "version: \(version)\nobjects:\n"
        for type in ObjectType.allCases {
            let i = info(type)
            s += "  \(type.rawValue):\n    name: \(quoted(i.name))\n    meaning: \(quoted(i.meaning))\n    properties: [\(i.properties.joined(separator: ", "))]\n    actions:\n"
            for action in i.actions { s += "      - \(quoted(action))\n" }
        }
        s += "relations:\n"
        for type in RelationType.allCases {
            let i = info(type)
            s += "  \(type.rawValue):\n    name: \(quoted(i.name))\n    meaning: \(quoted(i.meaning))\n    allowed:\n"
            for pair in i.allowed { s += "      - [\(pair.from.rawValue), \(pair.to.rawValue)]\n" }
        }
        s += "# 지시서의 초기 관계 유형 중 아직 기록하지 않는 것(지원하는 것처럼 표시하지 않음)\n"
        s += "not_recorded_yet: [\(notRecordedYet.joined(separator: ", "))]\n"
        return s
    }

    public static var rulesYAML: String {
        var s = fileNote + "# 기록되는 모든 관계가 지켜야 하는 규칙입니다. `inotch ontology check`가 같은 규칙으로 검사합니다.\n"
        s += "version: \(version)\nrules:\n"
        for rule in rules { s += "  - id: \(rule.id)\n    rule: \(quoted(rule.text))\n    check: \(quoted(rule.check))\n" }
        return s
    }

    /// Writes schema.yaml and rules.yaml into `<brain>/ontology/` when they are missing or differ.
    public static func publishFiles(brain: URL) throws {
        let dir = brain.appendingPathComponent("ontology")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, text) in [("schema.yaml", schemaYAML), ("rules.yaml", rulesYAML)] {
            let url = dir.appendingPathComponent(name), data = Data(text.utf8)
            if (try? Data(contentsOf: url)) != data { try AtomicFile.write(data, to: url) }
        }
    }
}

/// Objects and relations of one project, built from what verified snapshots hold and the reader may see.
public struct OntologyGraph: Encodable, Equatable, Sendable {
    public struct Object: Encodable, Equatable, Sendable {
        public let id, type, label: String
        public let properties: [String: String]
        /// Not confirmed by the user yet (a decision candidate, an agent's claim of completion).
        public let review: Bool
    }

    public struct Relation: Encodable, Equatable, Sendable {
        public let type, from, to: String
        /// Ids of evidence objects.
        public let evidence: [String]
        /// "recorded" or "review".
        public let status: String
    }

    public struct Violation: Equatable, Sendable {
        public let rule, subject, message: String
    }

    public var objects: [Object]
    public var relations: [Relation]

    public init(objects: [Object] = [], relations: [Relation] = []) {
        self.objects = objects; self.relations = relations
    }

    // MARK: build

    /// Pure: the same inputs give the same graph, objects and relations in a stable order.
    /// - Parameters:
    ///   - entries: decisions and tasks as a permitted reader sees them (`SnapCoordinator.context`).
    ///   - files: changed files with only the changes of permitted sessions.
    ///   - digests: permitted sessions.
    public static func build(projectId: String, root: String, entries: [BrainEntry], files: [FileHistory], digests: [SessionDigest]) -> OntologyGraph {
        var objects: [String: Object] = [:], order: [String] = []
        var relations: [Relation] = []
        func add(_ id: String, _ type: Ontology.ObjectType, _ label: String, _ properties: [String: String] = [:], review: Bool = false) {
            guard objects[id] == nil else { return }
            objects[id] = Object(id: id, type: type.rawValue, label: label, properties: properties, review: review)
            order.append(id)
        }
        // One record can be evidence for several things (a session's first record that is also a cited run).
        // The first mention must not hide what a later one knows: keep the more specific kind and the exit code.
        let rank = ["session_record": 0, "statement": 1, "file_change": 2, "run": 3]
        func evidence(_ delivery: String, kind: String, at: String, session: String, exit: Int? = nil) -> String {
            let id = "evidence/" + delivery
            var properties = ["kind": kind, "at": at, "session": session]
            if let exit { properties["exit_code"] = String(exit) }
            guard let known = objects[id] else {
                add(id, .evidence, kind, properties)
                return id
            }
            var merged = known.properties
            if (rank[kind] ?? 0) > (rank[merged["kind"] ?? ""] ?? 0) { merged["kind"] = kind }
            if let code = properties["exit_code"] { merged["exit_code"] = code }
            if merged != known.properties {
                objects[id] = Object(id: id, type: known.type, label: merged["kind"] ?? known.label, properties: merged, review: known.review)
            }
            return id
        }
        func relate(_ type: Ontology.RelationType, _ from: String, _ to: String, _ evidence: [String], review: Bool = false) {
            let cited = Array(Set(evidence)).sorted()
            relations.append(Relation(type: type.rawValue, from: from, to: to, evidence: cited,
                                      status: review || cited.isEmpty || objects[from]?.review == true ? "review" : "recorded"))
        }

        let project = "project/" + projectId
        add(project, .project, URL(fileURLWithPath: root).lastPathComponent.precomposedStringWithCanonicalMapping,
            ["name": URL(fileURLWithPath: root).lastPathComponent.precomposedStringWithCanonicalMapping, "path": Renderer.home(root)])

        // Sessions, the agents that ran them and the orchestrators that started them.
        var known = Set<String>()
        for digest in digests.sorted(by: { ($0.first, $0.policySession) < ($1.first, $1.policySession) }) {
            let session = "session/" + digest.policySession
            let provider = String(digest.policySession.prefix { $0 != ":" })
            add(session, .session, digest.agent + " · " + String(digest.sessionId.prefix(8)),
                ["agent": provider, "from": ISOTime.string(digest.first), "to": ISOTime.string(digest.last),
                 "requests": String(digest.requests), "tools": String(digest.tools), "failures": String(digest.failures)])
            known.insert(session)
            let agent = "agent/" + provider
            add(agent, .agent, digest.agent, ["provider": provider])
            let started = evidence(digest.firstEvent, kind: "session_record", at: ISOTime.string(digest.first), session: digest.policySession)
            relate(.belongsTo, started, session, [started])
            relate(.belongsTo, session, project, [started])
            relate(.performs, agent, session, [started])
            if let paseo = digest.paseoId, let record = digest.paseoEvent {
                let orchestrator = "agent/paseo:" + paseo
                add(orchestrator, .agent, "Paseo · " + String(paseo.prefix(8)), ["provider": "paseo"])
                let seen = evidence(record, kind: "session_record", at: ISOTime.string(digest.first), session: digest.policySession)
                if seen != started { relate(.belongsTo, seen, session, [seen]) }
                relate(.delegatedTo, orchestrator, session, [seen])
            }
        }

        // Files and the sessions that changed them.
        for file in files {
            guard !file.changes.isEmpty else { continue }
            let artifact = "artifact/" + file.path
            var properties = ["path": FileHistory.display(file.path, root: root), "changes": String(file.changes.count)]
            // A session of this project may write elsewhere (an agent's own memory folder, a sibling checkout).
            // Only an absolute path can be outside: a patch names its files relative to the project.
            if file.path.hasPrefix("/"), !Renderer.isInside(file.path, root: root) { properties["outside_project"] = "true" }
            add(artifact, .artifact, FileHistory.display(file.path, root: root), properties)
            var all: [String] = []
            for (session, changes) in Dictionary(grouping: file.changes, by: \.policySession).sorted(by: { $0.key < $1.key }) {
                let cited = changes.map { change in
                    evidence(change.deliveryId, kind: "file_change", at: ISOTime.string(change.timestamp), session: session)
                }
                all += cited
                let id = "session/" + session
                guard known.contains(id) else { continue }
                for item in Set(cited).sorted() { relate(.belongsTo, item, id, [item]) }
                relate(.produces, id, artifact, cited)
            }
            relate(.belongsTo, artifact, project, all)
        }

        // Decisions and tasks, what they cite and what replaced what.
        let ids = Set(entries.map(\.id))
        for entry in entries.sorted(by: { ($0.kind, $0.id) < ($1.kind, $1.id) }) {
            let decision = entry.kind == "decision"
            let id = (decision ? "decision/" : "task/") + entry.id
            let review = entry.state == "pending" || entry.state == "done_claimed"
            var properties = ["statement": entry.title, "status": entry.state]
            if let topic = entry.topic { properties["key"] = topic }
            if !entry.reason.isEmpty { properties["reason"] = entry.reason }
            if let reason = entry.pendingReason { properties["pending_reason"] = reason }
            if let next = entry.supersededBy, ids.contains(next) { properties["superseded_by"] = "decision/" + next }
            add(id, decision ? .decision : .task, entry.title, properties, review: review)
            var cited: [String] = []
            for citation in entry.citations {
                let item = evidence(citation.id, kind: "statement", at: citation.timestamp, session: citation.sessionKey)
                cited.append(item)
                if known.contains("session/" + citation.sessionKey) { relate(.belongsTo, item, "session/" + citation.sessionKey, [item]) }
                relate(.references, id, item, [item])
            }
            relate(.belongsTo, id, project, cited)
            for run in entry.linkedRuns ?? [] where decision && run.outcome == .exitedZero {
                let item = evidence(run.citation.id, kind: "run", at: run.citation.timestamp, session: run.citation.sessionKey, exit: run.exitCode ?? 0)
                if known.contains("session/" + run.citation.sessionKey) { relate(.belongsTo, item, "session/" + run.citation.sessionKey, [item]) }
                relate(.validates, item, id, [item])
            }
        }
        for entry in entries where entry.kind == "decision" {
            if let next = entry.supersededBy, let newer = entries.first(where: { $0.id == next }) {
                relate(.supersedes, "decision/" + next, "decision/" + entry.id, newer.citations.map { "evidence/" + $0.id })
            }
        }
        // One relation per (type, from, to); the same evidence can be reached twice (a session's first record that is
        // also a file change).
        var seen = Set<String>(), unique: [Relation] = []
        for relation in relations where seen.insert(relation.type + "\n" + relation.from + "\n" + relation.to).inserted { unique.append(relation) }
        return OntologyGraph(objects: order.compactMap { objects[$0] }, relations: unique)
    }

    // MARK: validate

    /// Checks every relation against the schema and the rules. A graph the builder made has no violations; the
    /// check exists so that a future change which breaks a rule is caught, and so that the rules are not only text.
    public func validate() -> [Violation] {
        let byId = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [Violation] = []
        for r in relations {
            let name = "\(r.type): \(r.from) → \(r.to)"
            guard let from = byId[r.from], let to = byId[r.to] else {
                out.append(.init(rule: "endpoints_exist", subject: name, message: "없는 객체를 가리킵니다"))
                continue
            }
            guard let type = Ontology.RelationType(rawValue: r.type), let a = Ontology.ObjectType(rawValue: from.type),
                  let b = Ontology.ObjectType(rawValue: to.type), Ontology.info(type).allowed.contains(.init(from: a, to: b)) else {
                out.append(.init(rule: "allowed_types", subject: name, message: "\(from.type) → \(to.type)는 \(r.type)에 허용되지 않습니다"))
                continue
            }
            if r.status == "recorded" {
                if r.evidence.isEmpty || !r.evidence.allSatisfy({ byId[$0]?.type == Ontology.ObjectType.evidence.rawValue }) {
                    out.append(.init(rule: "evidence_required", subject: name, message: "근거 기록이 없는데 기록된 것으로 표시됐습니다"))
                }
                if from.review { out.append(.init(rule: "unconfirmed_to_review", subject: name, message: "검토 중인 객체의 관계가 기록된 것으로 표시됐습니다")) }
            } else if r.status != "review" {
                out.append(.init(rule: "evidence_required", subject: name, message: "알 수 없는 상태 \(r.status)"))
            }
            if type == .validates, from.properties["exit_code"] != "0" {
                out.append(.init(rule: "success_needs_record", subject: name, message: "종료 코드 0의 실행 기록이 아닙니다"))
            }
        }
        for object in objects where object.type == Ontology.ObjectType.decision.rawValue {
            if let next = object.properties["superseded_by"],
               !relations.contains(where: { $0.type == Ontology.RelationType.supersedes.rawValue && $0.from == next && $0.to == object.id }) {
                out.append(.init(rule: "supersession_kept", subject: object.id, message: "대체한 결정과의 관계가 없습니다"))
            }
        }
        return out
    }

    // MARK: read

    /// Objects whose id, label or a property contains the text (case-insensitive, composed and decomposed Hangul alike).
    public func find(_ text: String) -> [Object] {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return [] }
        return objects.filter { object in
            object.type != Ontology.ObjectType.evidence.rawValue
                && ([object.id, object.label] + object.properties.values).contains { $0.localizedCaseInsensitiveContains(wanted) }
        }
    }

    /// Relations that start or end at the object.
    public func relations(of id: String) -> [Relation] { relations.filter { $0.from == id || $0.to == id } }

    public var counts: (objects: [String: Int], relations: [String: Int], review: Int) {
        (Dictionary(grouping: objects, by: \.type).mapValues(\.count), Dictionary(grouping: relations, by: \.type).mapValues(\.count),
         objects.filter(\.review).count)
    }
}

public extension SnapCoordinator {
    /// The project's ontology: verified snapshots only, permitted sessions only, and statements only where the
    /// project stores text (the same rules as `context`). Like `context`, this is what the user's own windows may
    /// show; a terminal or an agent must first pass `Policy.terminalScope` (read permission), as the CLI and the
    /// MCP server do.
    func ontology(project: Policy.Project, policy: Policy) throws -> OntologyGraph {
        try ontology(from: context(project: project, policy: policy), project: project, policy: policy)
    }

    /// The same graph from a context result that was already read for this project and policy (a page that shows
    /// decisions has one), and from session digests if those were already counted too.
    func ontology(from result: ContextResult, project: Policy.Project, policy: Policy, digests known: [SessionDigest]? = nil) throws -> OntologyGraph {
        let permits = { (session: String) in policy.permits(session: session, in: project) }
        let digests = try known ?? SessionDigest.digests(store.verifiedEvents(project: result.project).filter { permits($0.event.sessionKey) })
        let files = try store.fileHistory(project: result.project).compactMap { file -> FileHistory? in
            let changes = file.changes.filter { permits($0.policySession) }
            return changes.isEmpty ? nil : FileHistory(path: file.path, changes: changes)
        }
        return OntologyGraph.build(projectId: result.project, root: project.root, entries: result.entries, files: files, digests: digests)
    }
}
