import Foundation
import Testing
@testable import InfinityCore

@Test func historyFormattingKeepsExistingIdentifiers() {
    // 이전 버전이 저장한 식별자와 매니페스트는 바이트 단위로 같아야 한다.
    #expect(Hashing.sha256Hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(Hashing.sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(Hashing.sha256Hex(Data(0...255)) == "40aff2e9d2d8922e47afd4648e6967497158785fbd1da870e7110266bf944880")
}

@Test func replayRetainsCustomDecisionsAndOlderSources() throws {
    struct Custom: KnowledgeExtractor {
        func extract(_ events: [StoredEvent]) -> [KnowledgeCandidate] {
            events.filter { $0.event.payload["text"] == "MOCK-first" }.map { record in
                let event = record.event
                return KnowledgeCandidate(kind: .decision, stone: .mind, content: "MOCK-custom", attrs: [:],
                    verification: .userStated, sourceDeliveryIds: [event.deliveryId], timestamp: event.timestamp,
                    topicKey: "custom", reason: "MOCK", origin: .marker, isMock: true)
            }
        }
    }
    let root = try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"])
    let brain = URL(fileURLWithPath: root).appendingPathComponent("MOCK-replay")
    try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
    let store = try Store(path: brain.appendingPathComponent("memory.db").path)
    let snap = SnapCoordinator(store: store, brain: brain)
    snap.extractors.append(Custom())
    let project = ProjectIdentity.projectId(root: root)
    var ids: [String] = []
    for (i, text) in ["MOCK-first", "[할일 later] MOCK-second", "[완료 later]"].enumerated() {
        let e = CommonEvent(agentType: .codex, sessionId: "MOCK-\(i)", projectId: project,
            projectRoot: root, eventType: .promptSubmitted, timestamp: Date(timeIntervalSince1970: Double(10 + i)),
            origin: .devMock, sourceName: "MOCK", payload: ["text": text], verification: .userStated)
        ids.append(e.deliveryId)
        try store.insert(e)
        #expect(try snap.snap(projectId: project).status == .verified)
    }
    let rows = try store.db.query("SELECT status,sources_json FROM decision_versions ORDER BY status")
    #expect(rows.compactMap { $0.str("status") } == ["current", "done"])
    let links = try rows.map { row in
        try JSONDecoder().decode([String].self, from: Data((row.str("sources_json") ?? "").utf8))
    }
    #expect(links.first == [ids[0]])
    #expect(Set(links.last ?? []) == Set(ids.dropFirst()))
    let items = try snap.loadItems(projectId: project)
    #expect(items.count == 1 && items.values.first?.sources == [ids[0]])
}
