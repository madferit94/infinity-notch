import Foundation
import Testing
@testable import InfinityCore

@Test func emptyMarkerCannotBorrowTheFollowingLine() {
    let rows = MarkerParser.parse("[할일 empty]  \n다른 요청\n[결정 db] SQLite 이유:\n다음 문장\n[완료 first]\n[완료 second]")
    #expect(!rows.contains { $0.kind == .todo })
    #expect(rows.first { $0.kind == .decision }?.reason == nil)
    #expect(rows.filter { $0.kind == .todoDone }.map(\.key) == ["first", "second"])
}

@Test func duplicateReviewBindsBothSourcesAndRechecksPermissions() throws {
    let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"]))
        .appendingPathComponent("MOCK-review")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let store = try Store(path: folder.appendingPathComponent("memory.db").path)
    let snap = SnapCoordinator(store: store, brain: folder)
    let scope = Policy.Project(root: folder.path)
    var policy = Policy(projects: [scope])
    let project = ProjectIdentity.projectId(root: folder.path)
    for (id, text) in [("one", "[결정 base] SQLite 유지 이유: 복원"),
                       ("two", "[결정 store] sqlite  유지 이유: 비용"),
                       ("three", "[결정 replace] SQLite 교체 이유: 동시성")] {
        try store.insert(CommonEvent(agentType: .codex, sessionId: id, projectId: project, projectRoot: scope.root,
            eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK", payload: ["text": text], verification: .userStated))
    }
    let pin = try #require(snap.snap(projectId: project).snapId)
    let page = try snap.context(project: scope, policy: policy)
    #expect(page.entries.filter { $0.state == "current" }.count == 3)
    let question = try #require(page.review.questions.first { $0.kind.rawValue == "similarDecision" })
    let result = try snap.reviewQuestion(project: scope, policy: policy, snapshot: pin, id: question.id)
    #expect(result.questions.first?.records.map(\.id) == question.records.map(\.id))
    #expect(Set(question.records.compactMap(\.topic)) == ["base", "store"])
    policy.sessionsDeny = ["codex:two"]
    #expect(throws: ContextError.questionMissing) {
        try snap.reviewQuestion(project: scope, policy: policy, snapshot: pin, id: question.id)
    }
}

@Test func reusedPaseoIDDoesNotKeepAnOldProjectLive() throws {
    let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"]))
    let store = try Store(path: folder.appendingPathComponent("MOCK-absent.db").path)
    let roots = ["A", "B"].map { folder.appendingPathComponent($0).path }
    let policy = Policy(projects: roots.map { .init(root: $0) })
    for root in roots {
        let list = try JSONSerialization.data(withJSONObject: [
            ["id": "MOCK-reused", "provider": "codex", "status": "running", "cwd": root]])
        let result = try PaseoLink.evaluate(list: list, permits: nil, policy: policy, mock: true)
        for event in result.events { try store.insert(event) }
        try store.markAbsentPaseoAgents(present: result.present, origin: .devMock, observations: result.events)
    }
    let rows = try store.sessions()
    #expect(rows.first { $0.projectRoot == roots[0] }?.status == .unknown)
    #expect(rows.first { $0.projectRoot == roots[1] }?.status == .running)
}
