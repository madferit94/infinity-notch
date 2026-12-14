import Foundation

/// A user cited an observed completion in the reason attached to a specific decision version.
struct DeclaredRun: Codable, Hashable {
    let declaration, run: String
    let outcome: RunOutcome
    let exitCode: Int?

    private static let reference = try! NSRegularExpression(pattern:
        #"(?<![\w:/-])inotch:run:(d_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?![\w-])"#)

    static func index(decisions: [DecisionVersion], events: [StoredEvent], generations: [String: Int64]) -> [String: [DeclaredRun]]? {
        let declarations = events.filter {
            let e = $0.event
            return e.eventType == .promptSubmitted && e.verification == .userStated &&
                e.payload["text"]?.contains("inotch:run:") == true
        }
        guard !declarations.isEmpty else { return nil }
        let versions = Dictionary(uniqueKeysWithValues: decisions.map { ($0.versionId, Set($0.sources)) })
        let runs = Dictionary(uniqueKeysWithValues: events.filter {
            $0.event.verification == .observed && [.toolCompleted, .toolFailed].contains($0.event.eventType)
        }.map { ($0.event.deliveryId, $0) })
        var links: [String: Set<DeclaredRun>] = [:]
        for stored in declarations {
            let e = stored.event
            for marker in MarkerParser.parse(e.payload["text"] ?? "") where marker.kind == .decision {
                guard let reason = marker.reason else { continue }
                let version = DecisionResolver.versionID(project: e.projectId, topic: marker.key, statement: marker.statement)
                guard versions[version]?.contains(e.deliveryId) == true else { continue }
                let text = reason as NSString
                for match in reference.matches(in: reason, range: NSRange(location: 0, length: text.length)) {
                    let id = text.substring(with: match.range(at: 1))
                    guard let run = runs[id], run.seq < stored.seq, run.event.projectId == e.projectId,
                          run.event.projectRoot == e.projectRoot,
                          generations[id, default: .max] <= generations[e.deliveryId, default: .max] else { continue }
                    let code = run.event.payload["exit_code"].flatMap(Int.init)
                    let outcome: RunOutcome
                    if run.event.eventType == .toolFailed { outcome = .toolFailed }
                    else if let code { outcome = code == 0 ? .exitedZero : .exitedNonzero }
                    else { outcome = .unknown }
                    links[version, default: []].insert(DeclaredRun(declaration: e.deliveryId, run: id, outcome: outcome, exitCode: code))
                }
            }
        }
        guard !links.isEmpty else { return nil }
        return links.mapValues { $0.sorted { ($0.declaration, $0.run) < ($1.declaration, $1.run) } }
    }
}

public enum RunOutcome: String, Codable, Sendable {
    case exitedZero = "exited_zero", exitedNonzero = "exited_nonzero", toolFailed = "tool_failed", unknown
}

public struct DecisionRunEvidence: Codable, Identifiable {
    public var id: String { citation.id }
    public let declarations: [String]
    public let outcome: RunOutcome
    public let exitCode: Int?
    public let citation: BrainCitation
}

extension ContextIndex {
    func evidence(for version: String, citations: [String: BrainCitation]) -> [DecisionRunEvidence]? {
        guard let links = runLinks?[version] else { return nil }
        let groups = Dictionary(grouping: links, by: \.run)
        let evidence = groups.keys.sorted().compactMap { id -> DecisionRunEvidence? in
            guard let group = groups[id], let first = group.first, let citation = citations[id] else { return nil }
            return DecisionRunEvidence(declarations: group.map(\.declaration).sorted(), outcome: first.outcome,
                                       exitCode: first.exitCode, citation: citation)
        }
        return evidence.isEmpty ? nil : evidence
    }
}
