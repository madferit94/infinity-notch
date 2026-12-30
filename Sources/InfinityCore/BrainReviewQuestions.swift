import Foundation

/// A read-only question about specific records in one authorized snapshot.
public struct BrainReviewQuestion: Encodable, Identifiable {
    public enum Kind: String, Encodable { case changedDecision, pendingDecision, compareSessions, citedRunFailed, similarDecision }
    public let kind: Kind
    public let prompt: String
    public let records: [BrainEntry]
    public let id: String

    fileprivate init(kind: Kind, prompt: String, record: BrainEntry, successor: BrainEntry? = nil) {
        self.kind = kind
        self.prompt = prompt
        self.records = [record] + (successor.map { [$0] } ?? [])
        // A pair must not silently point at a different record after a permission change.
        let suffix = kind == .similarDecision ? successor.map { "/" + $0.id } ?? "" : ""
        self.id = kind.rawValue + "/" + record.id + suffix
    }
}

public struct BrainReview: Encodable {
    public let project, state: String
    public let snapshot: String?
    public let questions: [BrainReviewQuestion]

    public func selecting(_ id: String) throws -> Self {
        guard let question = questions.first(where: { $0.id == id }) else { throw ContextError.questionMissing }
        return Self(project: project, state: state, snapshot: snapshot, questions: [question])
    }
}

public extension ContextResult {
    var review: BrainReview {
        var questions: [BrainReviewQuestion] = []
        if state == "verified", snapshot != nil {
            let decisions = entries.filter { $0.kind == "decision" && !$0.citations.isEmpty }
            let byID = Dictionary(uniqueKeysWithValues: decisions.map { ($0.id, $0) })
            for old in decisions where old.state == "superseded" {
                if let id = old.supersededBy, let next = byID[id], id != old.id {
                    questions.append(.init(kind: .changedDecision,
                        prompt: "어떤 이유로 이 결정이 바뀌었나요?", record: old, successor: next))
                }
            }
            for entry in decisions where entry.state == "pending" {
                questions.append(.init(kind: .pendingDecision,
                    prompt: entry.pendingReason == "withdrawn" ? "철회된 결정에 의존하는 작업이 남아 있나요?" :
                        entry.pendingReason == "needs_review" ? "이 결정의 조건이 충족됐거나 재검토가 끝났나요?" :
                        entry.isInferredCandidate ? "원문에서 이 결정을 내렸다는 근거를 확인할 수 있나요?" :
                        "이 제안을 채택하기 전에 무엇을 확인해야 하나요?", record: entry))
            }
            // Only group the same words, ignoring case and runs of whitespace.
            // Keep punctuation (C and C++ differ), reasons and all original entries.
            var firstByTitle: [String: BrainEntry] = [:]
            for entry in decisions where entry.state == "current" {
                let title = DecisionResolver.norm(entry.title).lowercased()
                if !title.isEmpty, entry.topic != nil {
                    if let first = firstByTitle[title], first.topic != entry.topic {
                        questions.append(.init(kind: .similarDecision,
                            prompt: "다른 키에 같은 문장이 있습니다. 근거와 이유를 비교해 하나로 정리할까요?",
                            record: first, successor: entry))
                    } else {
                        firstByTitle[title] = entry
                    }
                }
                if entry.linkedRuns?.contains(where: { $0.outcome == .toolFailed || $0.outcome == .exitedNonzero }) == true {
                    questions.append(.init(kind: .citedRunFailed,
                        prompt: "이 결정에서 인용한 실행은 왜 실패했나요?", record: entry))
                }
                let sessions = Set(entry.citations.map(\.sessionKey))
                if sessions.count > 1 {
                    questions.append(.init(kind: .compareSessions,
                        prompt: "이 결정에 연결된 세션 " + String(sessions.count) + "개는 각각 어떤 근거를 남겼나요?",
                        record: entry))
                }
            }
        }
        return BrainReview(project: project, state: state, snapshot: snapshot, questions: questions)
    }
}
