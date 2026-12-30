import Foundation

/// A knowledge candidate produced by an extractor. Extractors are pluggable (KnowledgeExtractor):
/// - RuleFactsExtractor: deterministic observed facts (no LLM)
/// - ExplicitMarkerExtractor: decisions/todos the user or agent stated explicitly
/// - (future) a semantic extractor using an approved model can emit the same `.decision`/`.todo`
///   candidates with `origin: .semantic`. Its outputs resolve through the same DecisionResolver.
///   The manual marker is NOT the product's intended long-term input; it is the first, cost-free source.
public struct KnowledgeCandidate: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case requirement, command, fileChanged = "file_changed", error, agentReport = "agent_report", decision, todo, todoDone = "todo_done" }
    public enum Origin: String, Codable, Sendable { case rule, marker, semantic }
    public var kind: Kind
    public var stone: Stone
    public var content: String
    public var attrs: [String: String]
    public var verification: VerificationStatus
    public var sourceDeliveryIds: [String]
    public var timestamp: Date
    public var topicKey: String?
    public var reason: String?
    public var origin: Origin
    public var isMock: Bool

    public func itemId(project: String) -> String {
        let norm = content.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // The file of a failed tool is part of its identity; items without one keep the ids they always had.
        let file = attrs["file"].map { "|" + $0 } ?? ""
        return "k_" + String(Hashing.sha256Hex("\(project)|\(kind.rawValue)|\(norm)|\(attrs["exit_code"] ?? "")\(file)").prefix(20))
    }
}

public protocol KnowledgeExtractor {
    func extract(_ events: [StoredEvent]) -> [KnowledgeCandidate]
    func decisionCandidates(_ events: [StoredEvent]) -> [KnowledgeCandidate]
}

public extension KnowledgeExtractor {
    // 외부 추출기의 결정과 할 일도 기존처럼 전체 시간순으로 재계산한다.
    func decisionCandidates(_ events: [StoredEvent]) -> [KnowledgeCandidate] { extract(events) }
}

public struct RuleFactsExtractor: KnowledgeExtractor {
    public init() {}
    // 요청, 명령, 변경 파일과 오류는 새 범위만 추출하고 이후에는 원장에서 읽는다.
    public func decisionCandidates(_ events: [StoredEvent]) -> [KnowledgeCandidate] { [] }
    public func extract(_ events: [StoredEvent]) -> [KnowledgeCandidate] {
        var out: [KnowledgeCandidate] = []
        for s in events {
            let e = s.event
            let mock = e.origin == .devMock
            func add(_ kind: KnowledgeCandidate.Kind, _ stone: Stone, _ content: String, _ attrs: [String: String] = [:], _ v: VerificationStatus) {
                guard !content.isEmpty else { return }
                out.append(KnowledgeCandidate(kind: kind, stone: stone, content: content, attrs: attrs, verification: v,
                                              sourceDeliveryIds: [e.deliveryId], timestamp: e.timestamp, origin: .rule, isMock: mock))
            }
            switch e.eventType {
            case .promptSubmitted:
                // A notice that another agent finished is not something anyone asked for. A prompt another agent
                // sent is a request, but that agent's: it keeps the standing its record has.
                if e.isAgentNotification { break }
                if let t = e.payload["text"] { add(.requirement, .soul, MarkerParser.stripMarkers(t), [:], e.verification) }
            case .toolCompleted, .toolFailed:
                if e.eventType == .toolCompleted, EditCapture.tools.contains(e.payload["tool_name"] ?? ""),
                   let files = e.payload["files"], e.payload["exit_code"].flatMap(Int.init) ?? 0 == 0 {
                    for path in files.split(separator: "\n") {
                        add(.fileChanged, .power, String(path), ["tool": e.payload["tool_name"] ?? ""], .observed)
                    }
                }
                let tool = e.payload["tool_name"] ?? ""
                var attrs = ["tool": tool]
                if let code = e.payload["exit_code"] { attrs["exit_code"] = code }
                if let command = e.payload["command"] { add(.command, .reality, command, attrs, .observed) }
                if e.eventType == .toolFailed || e.payload["exit_code"].flatMap(Int.init).map({ $0 != 0 }) == true {
                    // A failed Read/Edit has no command; without its file the line says nothing ("Read 실패").
                    if e.payload["command"] == nil, let file = e.payload["files"]?.split(separator: "\n").first {
                        attrs["file"] = String(file)
                    }
                    add(.error, .reality, e.payload["command"] ?? (tool.isEmpty ? "도구 실패" : tool + " 실패"), attrs, .observed)
                }
            case .turnStopped:
                if let m = e.payload["last_assistant_message"] { add(.agentReport, .mind, MarkerParser.stripMarkers(m), [:], .agentClaim) }
            default: break
            }
        }
        return out
    }
}

public enum MarkerParser {
    // [결정 key] statement 이유: reason   |  [decision key] statement because: reason
    static let decision = try! NSRegularExpression(pattern:
        "^\\h*\\[(?:결정|decision)\\h+([a-z0-9][a-z0-9._-]{0,63})\\]\\h*(\\S.*?)(?:\\h+(?:이유|because)\\h*[:：]\\h*(.*?))?\\h*$",
        options: [.caseInsensitive, .anchorsMatchLines])
    static let todo = try! NSRegularExpression(pattern: "^\\h*\\[(?:할일|todo)\\h+([a-z0-9][a-z0-9._-]{0,63})\\]\\h*(\\S.*?)\\h*$",
        options: [.caseInsensitive, .anchorsMatchLines])
    static let done = try! NSRegularExpression(pattern: "^\\h*\\[(?:완료|done)\\h+([a-z0-9][a-z0-9._-]{0,63})\\]\\h*(.*?)\\h*$",
        options: [.caseInsensitive, .anchorsMatchLines])

    public struct Marker: Equatable { public let kind: KnowledgeCandidate.Kind; public let key: String; public let statement: String; public let reason: String? }

    public static func parse(_ text: String) -> [Marker] {
        guard text.utf8.contains(0x5b) else { return [] } // 모든 표식은 [ 로 시작
        var out: [Marker] = []
        let ns = text as NSString
        func g(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        let full = NSRange(location: 0, length: ns.length)
        for m in decision.matches(in: text, range: full) {
            // "이유:" with nothing after it (the copied confirmation line of a candidate that had no reason) is a
            // decision without a reason, not a statement ending in "이유:" and not a decision with a blank reason.
            let reason = g(m, 3)?.trimmingCharacters(in: .whitespaces)
            out.append(Marker(kind: .decision, key: g(m, 1)!.lowercased(), statement: g(m, 2)!, reason: reason?.isEmpty == false ? reason : nil))
        }
        for m in todo.matches(in: text, range: full) { out.append(Marker(kind: .todo, key: g(m, 1)!.lowercased(), statement: g(m, 2)!, reason: nil)) }
        for m in done.matches(in: text, range: full) { out.append(Marker(kind: .todoDone, key: g(m, 1)!.lowercased(), statement: g(m, 2) ?? "", reason: nil)) }
        return out
    }

    /// The one line a user sends to make an automatically found candidate a decision of their own:
    /// `[결정 key] statement 이유: reason`. The key is only a suggestion; a topic name reads better.
    public static func confirmation(of candidate: DecisionVersion) -> String {
        confirmation(versionId: candidate.versionId, statement: candidate.statement, reason: candidate.reason)
    }

    public static func confirmation(versionId: String, statement: String, reason: String?) -> String {
        func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        // "v_3f2a1c…" → "d-3f2a1c": a valid marker key that differs per candidate.
        let tail = versionId.firstIndex(of: "_").map { String(versionId[versionId.index(after: $0)...]) } ?? versionId
        let key = "d-" + String(tail.filter(\.isHexDigit).prefix(6)).lowercased()
        return "[결정 \(key)] " + flat(statement) + " 이유: " + flat(reason ?? "")
    }

    public static func stripMarkers(_ text: String) -> String {
        guard text.utf8.contains(0x5b) else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { parse(String($0)).isEmpty }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct ExplicitMarkerExtractor: KnowledgeExtractor {
    public init() {}
    public func extract(_ events: [StoredEvent]) -> [KnowledgeCandidate] {
        var out: [KnowledgeCandidate] = []
        for s in events {
            let e = s.event
            let text: String?
            switch e.eventType {
            case .promptSubmitted: text = e.payload["text"]
            case .turnStopped: text = e.payload["last_assistant_message"]
            default: text = nil
            }
            guard let text else { continue }
            for m in MarkerParser.parse(text) {
                out.append(KnowledgeCandidate(kind: m.kind, stone: .mind, content: m.statement, attrs: [:],
                                              verification: e.verification, sourceDeliveryIds: [e.deliveryId],
                                              timestamp: e.timestamp, topicKey: m.key, reason: m.reason?.isEmpty == true ? nil : m.reason,
                                              origin: .marker, isMock: e.origin == .devMock))
            }
        }
        return out
    }
}

public struct DecisionVersion: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case current, superseded, pending, open, done, doneClaimed = "done_claimed" }
    public var versionId: String
    public var kind: String        // decision | todo
    public var topicKey: String
    public var statement: String
    public var reason: String?
    public var status: Status
    public var supersededBy: String?
    public var pendingReason: String?
    public var firstTs: Date
    public var sources: [String]
    public var isMock: Bool
}

/// Pure function: all committed decision/todo candidates of a project → versions (DATA_MODEL v2 §5).
/// Same input → same output, so re-processing a range never changes the result.
public enum DecisionResolver {
    static func norm(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

    private static let caution = try! NSRegularExpression(pattern:
        #"(?:재검토|다시 검토|철회|결정 취소|보류|조건부|(?:라면|다면|하면|되면|있으면|없으면)(?:\s|$)|\b(?:if|unless|provided that|reconsider|revisit|withdraw|revoke|pending)\b)"#,
        options: .caseInsensitive)

    static func needsReview(_ text: String) -> Bool {
        caution.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func versionID(project: String, topic: String, statement: String) -> String {
        "v_" + String(Hashing.sha256Hex("\(project)|decision|\(topic)|\(norm(statement))").prefix(20))
    }

    public static func resolve(projectId: String, _ candidates: [KnowledgeCandidate], generations: [String: Int64] = [:]) -> [DecisionVersion] {
        var result: [DecisionVersion] = []
        /// When each topic last got its current decision.
        var topicChanged: [String: Date] = [:]
        let decisions = candidates.filter { $0.kind == .decision && $0.topicKey != nil }
        for (key, group) in Dictionary(grouping: decisions, by: { $0.topicKey! }).sorted(by: { $0.key < $1.key }) {
            var versions: [String: DecisionVersion] = [:]
            var order: [String] = []
            var currentId: String?
            var currentTs: Date?
            func generation(_ c: KnowledgeCandidate) -> Int64 { generations[c.sourceDeliveryIds.first ?? ""] ?? .max }
            let sorted = group.sorted {
                (generation($0), $0.timestamp, $0.sourceDeliveryIds.first ?? "") <
                    (generation($1), $1.timestamp, $1.sourceDeliveryIds.first ?? "")
            }
            for c in sorted {
                let vid = versionID(project: projectId, topic: key, statement: c.content)
                let review = needsReview(c.content)
                let conflict = c.verification == .userStated && sorted.contains {
                    generation($0) == generation(c) && $0.verification == .userStated &&
                    norm($0.content) != norm(c.content) && abs($0.timestamp.timeIntervalSince(c.timestamp)) <= 1
                }
                // Only an exact, reasoned user marker can revoke a previous decision.
                // A suggestion, a question, or a late delivery never revokes anything.
                if c.origin == .marker, !conflict, c.verification == .userStated || c.verification == .userConfirmed,
                   ["철회", "withdraw"].contains(norm(c.content).lowercased()), let reason = c.reason,
                   currentTs.map({ c.timestamp >= $0 }) ?? true {
                    if let cur = currentId {
                        versions[cur]?.status = .superseded
                        versions[cur]?.supersededBy = vid
                    }
                    let sources = (versions[vid]?.sources ?? []) + c.sourceDeliveryIds
                    if versions[vid] == nil { order.append(vid) }
                    versions[vid] = DecisionVersion(versionId: vid, kind: "decision", topicKey: key,
                        statement: c.content, reason: reason, status: .pending, supersededBy: nil,
                        pendingReason: "withdrawn", firstTs: c.timestamp, sources: sources, isMock: c.isMock)
                    currentId = nil
                    currentTs = c.timestamp
                    continue
                }
                if var existing = versions[vid] {
                    existing.sources.append(contentsOf: c.sourceDeliveryIds)
                    if c.origin != .semantic, existing.reason == nil, let r = c.reason,
                       c.verification == .userStated || c.verification == .userConfirmed { existing.reason = r }
                    // An explicit reaffirmation moves the ordering watermark even when no new version is created.
                    if !conflict, !review, c.origin != .semantic, (c.verification == .userStated || c.verification == .userConfirmed),
                       (existing.status == .current || c.reason != nil),
                       currentTs.map({ c.timestamp >= $0 }) ?? true {
                        if existing.status != .current {
                            if let cur = currentId { versions[cur]?.status = .superseded; versions[cur]?.supersededBy = vid }
                            existing.status = .current; existing.pendingReason = nil; existing.supersededBy = nil; existing.reason = c.reason
                        }
                        currentId = vid; currentTs = c.timestamp
                    }
                    versions[vid] = existing
                    continue
                }
                var v = DecisionVersion(versionId: vid, kind: "decision", topicKey: key, statement: c.content, reason: c.reason,
                                        status: .pending, supersededBy: nil, pendingReason: nil, firstTs: c.timestamp,
                                        sources: c.sourceDeliveryIds, isMock: c.isMock)
                if c.origin == .semantic {
                    v.pendingReason = "semantic_inference"
                } else if conflict {
                    v.pendingReason = "same_snap_conflict"
                } else if c.verification != .userStated && c.verification != .userConfirmed {
                    v.pendingReason = "agent_claim"
                } else if review {
                    v.pendingReason = "needs_review"
                } else if c.reason == nil {
                    v.pendingReason = "no_reason"
                } else if let ts = currentTs, c.timestamp < ts {
                    v.pendingReason = "late_arrival"
                } else {
                    if let cur = currentId { versions[cur]?.status = .superseded; versions[cur]?.supersededBy = vid }
                    v.status = .current
                    currentId = vid; currentTs = c.timestamp
                }
                versions[vid] = v
                order.append(vid)
            }
            result.append(contentsOf: order.compactMap { versions[$0] })
            topicChanged[key] = currentTs
        }
        // A candidate found automatically is settled once the user states the same sentence as a decision of
        // their own (see MarkerParser.confirmation): the explicit decision carries it and the candidate leaves the
        // review list. While that decision is current, repeating the plain sentence changes nothing. Once it has
        // been replaced, the plain sentence said again after the replacement is a new signal and comes back for
        // review. Sources are not moved, so who may read the decision does not change.
        var lastSaid: [String: Date] = [:]
        for c in decisions where c.origin == .semantic {
            let id = versionID(project: projectId, topic: c.topicKey!, statement: c.content)
            lastSaid[id] = max(lastSaid[id] ?? c.timestamp, c.timestamp)
        }
        let explicit = result.filter { $0.pendingReason != "semantic_inference" && ($0.status == .current || $0.status == .superseded) }
        result.removeAll { candidate in
            guard candidate.status == .pending, candidate.pendingReason == "semantic_inference" else { return false }
            let sentence = norm(candidate.statement), said = lastSaid[candidate.versionId] ?? candidate.firstTs
            return explicit.contains { decision in
                norm(decision.statement) == sentence
                    && (decision.status == .current || said <= (topicChanged[decision.topicKey] ?? .distantFuture))
            }
        }

        // Todos
        let todos = candidates.filter { ($0.kind == .todo || $0.kind == .todoDone) && $0.topicKey != nil }
        // The brain tools show each task with its id. An agent reporting back sometimes closes the
        // task by that id (`[완료 t_…]`) instead of its key; that is the same task, not a new one named after the id.
        func taskId(_ key: String) -> String { "t_" + String(Hashing.sha256Hex("\(projectId)|todo|\(key)").prefix(20)) }
        var keyOfId: [String: String] = [:]
        for key in Set(todos.compactMap(\.topicKey)) { keyOfId[taskId(key)] = key }
        for (key, group) in Dictionary(grouping: todos, by: { keyOfId[$0.topicKey!] ?? $0.topicKey! }).sorted(by: { $0.key < $1.key }) {
            let sorted = group.sorted { $0.timestamp < $1.timestamp }
            // The task as the person wrote it stands. An agent writing the same key later neither rewords it nor
            // reopens it after the person closed it; an agent's line defines only a task the person never wrote.
            // (Agents are told to leave `[할일 키]` lines and can see the existing keys, so they do reuse them.)
            func personal(_ c: KnowledgeCandidate) -> Bool { c.verification == .userStated || c.verification == .userConfirmed }
            guard let def = sorted.last(where: { $0.kind == .todo && personal($0) })
                    ?? sorted.last(where: { $0.kind == .todo }) ?? sorted.first else { continue }
            var status: DecisionVersion.Status = .open
            // What was said about it after the task was last written down. The person's own word settles it, and
            // an agent repeating the claim afterwards does not unsettle it; only writing the task again reopens it.
            let closing = sorted.filter { $0.kind == .todoDone && $0.timestamp >= def.timestamp }
            if !closing.isEmpty {
                status = closing.contains { $0.verification == .userStated } ? .done : .doneClaimed
            }
            let vid = taskId(key)
            // An agent may write a task down, and it helps the next session, but it is that agent's word for what
            // is left, not the person's. The task says so until the person writes it themselves.
            let agentWrote = def.kind == .todo && !personal(def)
            result.append(DecisionVersion(versionId: vid, kind: "todo", topicKey: key, statement: def.kind == .todo ? def.content : key,
                                          reason: nil, status: status, supersededBy: nil, pendingReason: agentWrote ? "agent_claim" : nil,
                                          firstTs: sorted.first!.timestamp, sources: sorted.flatMap { $0.sourceDeliveryIds },
                                          isMock: sorted.contains { $0.isMock }))
        }
        return result
    }
}
