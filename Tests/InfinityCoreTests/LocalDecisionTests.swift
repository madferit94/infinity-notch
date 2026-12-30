import Foundation
import Testing
@testable import InfinityCore

private struct DecisionCorpus: Decodable {
    struct Example: Decodable {
        let id, text, role: String
        let statement, reason: String?
        let challenge: Bool?
    }
    let label: String
    let cases: [Example]
}

@Test(arguments: ["decision-sentences", "decision-scope-regression"])
func naturalDecisionExamplesMatchStatementsReasonsAndOriginalEvents(_ fixture: String) throws {
    let url = try #require(Bundle.module.url(forResource: fixture, withExtension: "json", subdirectory: "Fixtures"))
    let corpus = try JSONDecoder().decode(DecisionCorpus.self, from: Data(contentsOf: url))
    let testRoot = try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"])
    let root = URL(fileURLWithPath: testRoot).appendingPathComponent(UUID().uuidString)
    let brain = root.appendingPathComponent("Brain")
    try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
    let scope = Policy.Project(root: root.path), policy = Policy(projects: [scope])
    let project = ProjectIdentity.projectId(root: scope.root)
    let store = try Store(path: brain.appendingPathComponent("memory.db").path)
    let snap = SnapCoordinator(store: store, brain: brain)
    var deliveries: [String: String] = [:]
    for example in corpus.cases {
        let assistant = example.role == "assistant"
        let fields = ["cwd": scope.root, "session_id": "MOCK-corpus", "hook_event_name": assistant ? "Stop" : "UserPromptSubmit",
                      assistant ? "last_assistant_message" : "prompt": example.text]
        var e = try IngestGate(policy: policy).evaluate(agent: .codex, stdin: JSONSerialization.data(withJSONObject: fields)).get()
        e.origin = .devMock
        e.sourceName = corpus.label
        deliveries[example.id] = e.deliveryId
        try store.insert(e)
    }
    let saved = try snap.snap(projectId: project)
    #expect(saved.status == .verified)
    let proposals = try store.db.query("SELECT candidates FROM semantic_batches WHERE project_id=?", [.text(project)]).flatMap { row in
        let json = try #require(row.str("candidates"))
        return try JSONDecoder().decode([KnowledgeCandidate].self, from: Data(json.utf8))
    }
    let positives = corpus.cases.filter { $0.statement != nil }.count
    var hits = 0, falsePositives = 0, exactReasons = 0
    for example in corpus.cases {
        let id = try #require(deliveries[example.id])
        let matches = proposals.filter { $0.sourceDeliveryIds.contains(id) }
        if let target = example.statement {
            if example.challenge == true && matches.isEmpty { continue }
            #expect(matches.count == 1, "\(example.id)")
            guard let proposal = matches.first else { continue }
            #expect(proposal.content == target && proposal.reason == example.reason, "\(example.id)")
            #expect(proposal.sourceDeliveryIds == [id] && proposal.origin == .semantic && proposal.isMock)
            if proposal.content == target {
                hits += 1
                if proposal.reason == example.reason { exactReasons += 1 }
            }
        } else {
            falsePositives += matches.count
            #expect(matches.isEmpty, "\(example.id)")
        }
    }
    print("MOCK natural_decisions fixture=\(fixture) cases=\(corpus.cases.count) positives=\(positives) proposed=\(proposals.count) correct=\(hits) false_positives=\(falsePositives) missed=\(positives-hits) matching_reason_or_nil=\(exactReasons)")
    #expect(try snap.snap(projectId: project).status == .noop)
}

@Test func localDecisionRequiresAnActionAndSkipsIndentedCode() {
    let texts = ["\n    We decided to copy all files.\n", "\n\tDB를 공유하기로 했습니다.",
                 "We decided to   .", "We decided to use SQLite because.", "I chose ---."]
    let input = texts.enumerated().map { i, text in
        SemanticInput(deliveryId: "MOCK-\(i)", text: text, verification: .userStated, eventType: .promptSubmitted)
    }
    #expect(LocalDecisionProvider().propose(from: input).isEmpty)
}

@Test func conditionalReviewAndWithdrawalAreNotNewCommitments() {
    let texts = ["테스트가 통과하면 배포하기로 했다.", "캐시 사용을 재검토하기로 했다.",
                 "기존 결정을 철회하기로 했다.", "We decided to deploy if tests pass."]
    for text in texts {
        let source = SemanticInput(deliveryId: "MOCK", text: text, verification: .userStated, eventType: .promptSubmitted)
        #expect(LocalDecisionProvider().propose(from: [source]).isEmpty)
    }
}
