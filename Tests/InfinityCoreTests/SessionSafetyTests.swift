import Foundation
import Testing
@testable import InfinityCore

@Test func listingRetainsAttentionWithoutKeepingApprovalDetails() throws {
    let root = try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"])
    let policy = Policy(projects: [.init(root: root)])
    let rows: [[String: Any]] = [
        ["id": "one", "status": "idle", "requiresAttention": true],
        ["id": "two", "status": "idle", "requiresAttention": true, "pendingPermissions": [["text": "MOCK-PRIVATE"]]],
        ["id": "three", "status": "disconnected"],
        ["id": "four", "status": "idle", "requiresAttention": 1],
        ["id": "five", "status": "idle", "requiresAttention": false],
        ["id": "six", "status": "idle", "requiresAttention": true],
        ["id": "seven", "status": "closed"]
    ].map { $0.merging(["provider": "codex", "cwd": root, "name": "MOCK-PRIVATE"]) { a, _ in a } }
    let permits = [["agentId":"six","name":"MOCK-PRIVATE"],["agentId":"seven","name":"MOCK-PRIVATE"]]
    let result = try PaseoLink.evaluate(list: JSONSerialization.data(withJSONObject: rows),
        permits: JSONSerialization.data(withJSONObject: permits), policy: policy, mock: true)
    #expect(result.events.map { $0.payload["observed_status"] } == ["waiting_input", "waiting_approval", "disconnected",
        "idle", "idle", "waiting_approval", "completed"])
    #expect(result.events.allSatisfy { $0.payload.count == 1 && $0.eventType == .statusObserved })
    #expect(!String(decoding: try JSONEncoder().encode(result.events), as: UTF8.self).contains("MOCK-PRIVATE"))
}

@Test func narrowingAProjectHidesPreviouslyCollectedPromptWithoutErasingIt() throws {
    let root = try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"])
    let store = try Store(path: root + "/MOCK-redaction.db")
    let project = ProjectIdentity.projectId(root: root)
    try store.insert(CommonEvent(agentType: .codex, sessionId: "MOCK-privacy", projectId: project, projectRoot: root,
        eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK", payload: ["text":"MOCK-PRIVATE"]))
    let rows = try store.sessions()
    var policy = Policy(projects: [.init(root: root)])
    #expect(Policy.visibleSessions(rows, policy: policy).first?.lastPrompt == "MOCK-PRIVATE")
    policy.projects[0].wiki = false
    #expect(Policy.visibleSessions(rows, policy: policy).first?.status == .running)
    #expect(Policy.visibleSessions(rows, policy: policy).first?.lastPrompt == nil)
    policy.projects[0].wiki = true
    policy.projects[0].textMode = .metadataOnly
    #expect(Policy.visibleSessions(rows, policy: policy).first?.lastPrompt == nil)
    policy.sessionsDeny = ["codex:MOCK-privacy"]
    #expect(Policy.visibleSessions(rows, policy: policy).isEmpty)
    #expect(try store.sessions().first?.lastPrompt == "MOCK-PRIVATE")
}

@Test func latestRequestIsStableWhenSeveralArriveInOneMillisecond() throws {
    let root = try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"])
    let store = try Store(path: root + "/MOCK-same-time.db")
    let project = ProjectIdentity.projectId(root: root)
    for (i, second) in [12, 12, 11].enumerated() {
        try store.insert(CommonEvent(agentType: .codex, sessionId: "MOCK-tie", projectId: project, projectRoot: root,
            eventType: .promptSubmitted, timestamp: Date(timeIntervalSince1970: Double(second)), origin: .devMock,
            sourceName: "MOCK", providerKeys: ["prompt_id": String(i)], payload: ["text": "MOCK-\(i)"]))
    }
    #expect(try store.sessions().first?.lastPrompt == "MOCK-1")
}
