import Foundation
import Testing
@testable import InfinityCore

/// 이전 공개본과 원장은 보존하지만, 새 세대에 허용하지 않은 세션의 요청·결정·할 일이 넘어가면 안 된다.
@Test func narrowerPolicyLimitsNewPagesAndPreservesSourceHistory() throws {
    let root = try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"])
    let brain = URL(fileURLWithPath: root).appendingPathComponent("MOCK-publication")
    try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
    let store = try Store(path: brain.appendingPathComponent("memory.db").path)
    let snap = SnapCoordinator(store: store, brain: brain)
    let project = ProjectIdentity.projectId(root: root)
    var policy = Policy(projects: [.init(root: root)])
    var step = 0
    func send(_ session: String, _ text: String) throws {
        step += 1
        try store.insert(CommonEvent(agentType: .codex, sessionId: session, projectId: project, projectRoot: root,
            eventType: .promptSubmitted, timestamp: Date(timeIntervalSince1970: Double(10 + step)),
            origin: .devMock, sourceName: "MOCK", payload: ["text":text], verification: .userStated))
    }
    func save() throws -> URL {
        let result = try snap.snap(projectId: project, publicationPolicy: policy)
        try #require(result.status == .verified)
        return try #require(result.genDir)
    }
    func read(_ directory: URL, _ name: String = "project.md") throws -> String {
        try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }
    try send("MOCK-first", "[결정 shared] PRIVATE-choice\n[할일 close] PRIVATE-task\nPRIVATE-request")
    let first = try save()
    let original = try read(first)
    #expect(original.contains("PRIVATE-request") && original.contains("PRIVATE-choice"))
    policy.sessionsDeny = ["codex:MOCK-first"]
    try send("MOCK-second", "[결정 shared] REPLACED-choice\n[완료 close]\n[결정 open] SAFE-choice\nSAFE-request")
    let next = try save()
    #expect(try read(next).contains("SAFE-request"))
    for name in ["project.md", "handoff.md", "context.json"] {
        let page = try read(next, name)
        #expect(!page.contains("PRIVATE-") && !page.contains("MOCK-first"))
        #expect(!page.contains("REPLACED-choice")) // 일부 근거만 보이는 주제는 변경 상태를 추측하지 않는다.
        #expect(page.contains("SAFE-choice"))
    }
    #expect(try read(first) == original)
    #expect(try store.eventCount() == 2)
    policy.sessionsDeny = []
    try send("MOCK-second", "MOCK-third")
    let restored = try save()
    #expect(try read(restored).contains("PRIVATE-request"))
    #expect(try read(restored).contains("REPLACED-choice"))
    #expect(try read(first) == original)
}

@Test func metadataOnlyDoesNotPublishWaitingRequestsRepliesOrCommands() throws {
    let root = try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"])
    let project = ProjectIdentity.projectId(root: root)
    let policy = Policy(projects: [.init(root: root, textMode: .metadataOnly)])
    let scope = try PublicationScope(policy: policy, root: root)
    func record(_ kind: EventType, _ payload: [String: String]) -> StoredEvent {
        let e = CommonEvent(agentType: .claude, sessionId: "MOCK-scope", projectId: project, projectRoot: root,
                            eventType: kind, origin: .devMock, sourceName: "MOCK", payload: payload)
        return StoredEvent(sessionKey: e.sessionKey, seq: 1, event: e, dupGroupId: nil, dupStatus: "none")
    }
    #expect(!scope.permits(record(.promptSubmitted, ["text":"MOCK"])))
    #expect(!scope.permits(record(.turnStopped, ["last_assistant_message":"MOCK"])))
    #expect(!scope.permits(record(.toolCompleted, ["command":"MOCK"])))
    #expect(scope.permits(record(.toolCompleted, ["tool_name":"Bash", "exit_code":"0"])))
    #expect(scope.permits(record(.promptSubmitted, ["text_length":"100"])))
    var denied = policy
    denied.projects[0].wiki = false
    #expect(throws: ContextError.denied) { try PublicationScope(policy: denied, root: root) }
}
