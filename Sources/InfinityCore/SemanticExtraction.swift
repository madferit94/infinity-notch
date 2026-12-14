import Foundation

/// Only sanitized prompt/response text is available. The provider does not receive filesystem paths or raw hooks.
public struct SemanticInput {
    public let deliveryId: String
    public let text: String
    public let verification: VerificationStatus
    public let eventType: EventType
}

public struct DecisionProposal {
    public let topic: String
    public let statement: String
    public let reason: String?
    public let sources: [String]

    public init(topic: String, statement: String, reason: String? = nil, sources: [String]) {
        self.topic = topic; self.statement = statement; self.reason = reason; self.sources = sources
    }
}

public protocol SemanticDecisionProvider {
    func propose(from input: [SemanticInput]) throws -> [DecisionProposal]
}

extension SnapCoordinator {
    func semanticCandidates(for events: [StoredEvent]) throws -> [KnowledgeCandidate] {
        guard let semanticProvider else { return [] }
        var observed: [String: CommonEvent] = [:]
        let inputs = events.compactMap { stored -> SemanticInput? in
            let e = stored.event
            let body: String?
            switch e.eventType {
            case .promptSubmitted: body = e.payload["text"]
            case .turnStopped: body = e.payload["last_assistant_message"]
            default: body = nil
            }
            guard let body, !body.isEmpty else { return nil }
            observed[e.deliveryId] = e
            return SemanticInput(deliveryId: e.deliveryId, text: body, verification: e.verification, eventType: e.eventType)
        }
        guard !inputs.isEmpty else { return [] }
        return try semanticProvider.propose(from: inputs).map { proposal in
            let ids = Set(proposal.sources).sorted()
            let sources = ids.compactMap { observed[$0] }
            guard proposal.topic.range(of: #"\A[a-z0-9][a-z0-9._-]{0,63}\z"#, options: .regularExpression) != nil,
                  SecretScanner.redact(proposal.topic).count == 0, !proposal.statement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !ids.isEmpty, sources.count == ids.count, let time = sources.map(\.timestamp).max() else {
                throw CocoaError(.coderInvalidValue)
            }
            func sanitized(_ text: String) -> String { SecretScanner.truncate(SecretScanner.redact(text).text, maxBytes: IngestGate.maxTextBytes) }
            return KnowledgeCandidate(kind: .decision, stone: .mind, content: sanitized(proposal.statement),
                                      attrs: [:], verification: .unknown, sourceDeliveryIds: ids, timestamp: time,
                                      topicKey: proposal.topic, reason: proposal.reason.map(sanitized), origin: .semantic,
                                      isMock: sources.contains { $0.origin == .devMock })
        }
    }
}
