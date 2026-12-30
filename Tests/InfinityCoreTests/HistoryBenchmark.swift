import Foundation
import Testing
@testable import InfinityCore

// INOTCH_BENCHMARK=1 scripts/test.sh --filter historyBenchmark
#if os(macOS)
@Test(.enabled(if: ProcessInfo.processInfo.environment["INOTCH_BENCHMARK"] == "1")) func historyBenchmark() throws {
    let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"]))
        .appendingPathComponent("MOCK-history")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let store = try Store(path: folder.appendingPathComponent("memory.db").path)
    let snap = SnapCoordinator(store: store, brain: folder)
    let scope = Policy.Project(root: folder.path)
    let id = ProjectIdentity.projectId(root: scope.root)
    func add(_ i: Int) throws {
        let body = i % 10 == 0 ? "[할일 key-\(i)] 검증 대상 \(i)" : "개발용 예시 \(i)"
        let e = CommonEvent(agentType: .codex, sessionId: "MOCK-history", projectId: id, projectRoot: scope.root,
                            eventType: .promptSubmitted, timestamp: Date(timeIntervalSince1970: Double(i + 100)),
                            origin: .devMock, sourceName: "MOCK", providerKeys: ["prompt_id": String(i)],
                            payload: ["text": body], verification: .userStated)
        guard try store.insert(e) else { throw CocoaError(.fileWriteUnknown) }
    }
    func timed(_ work: () throws -> Void) rethrows -> Double {
        let start = ProcessInfo.processInfo.systemUptime
        try work()
        return (ProcessInfo.processInfo.systemUptime - start) * 1000
    }
    var last = 0
    for size in [100, 1000, 5000] {
        for i in (last+1)...size { try add(i) }
        let batch = try timed { let result = try snap.snap(projectId: id); #expect(result.status == .verified) }
        try add(size+1)
        let single = try timed { let result = try snap.snap(projectId: id); #expect(result.status == .verified) }
        last = size+1
        let load = try timed { let items = try snap.loadItems(projectId: id); #expect(items.count == last - size / 10) }
        let searches = try (0..<5).map { _ in try timed {
            let result = try snap.context(project: scope, policy: Policy(projects: [scope]), query: "검증 대상 \(size)")
            #expect(result.entries.count == 1)
        } }
        print(String(format: "MOCK n=%d batch_ms=%.1f single_ms=%.1f items_ms=%.1f search_median_ms=%.1f",
                     size, batch, single, load, searches.sorted()[2]))
    }
}
#endif

@Test func snapUpdatesOnlyTouchedItemsAndPreservesTheirEarlierSources() throws {
    let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"]))
        .appendingPathComponent("MOCK-updates")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let store = try Store(path: folder.appendingPathComponent("memory.db").path)
    let snap = SnapCoordinator(store: store, brain: folder)
    let id = ProjectIdentity.projectId(root: folder.path)
    func add(_ i: Int, _ text: String, _ session: String) throws {
        let event = CommonEvent(agentType: .codex, sessionId: session, projectId: id, projectRoot: folder.path,
            eventType: .promptSubmitted, timestamp: Date(timeIntervalSince1970: Double(100+i)),
            origin: .devMock, sourceName: "MOCK", providerKeys: ["prompt_id": String(i)],
            payload: ["text": text], verification: .userStated)
        #expect(try store.insert(event))
    }
    try add(1, "그대로", "one")
    try add(2, "반복", "two")
    #expect(try snap.snap(projectId: id).status == .verified)
    try store.db.exec("""
        CREATE TEMP TABLE touched(content TEXT);
        CREATE TEMP TRIGGER record_update AFTER UPDATE ON knowledge_items
        BEGIN INSERT INTO touched VALUES (NEW.content); END;
        """)
    try add(3, "반복", "one")
    try add(4, "신규", "two")
    #expect(try snap.snap(projectId: id).status == .verified)
    let updated = try store.db.query("SELECT content FROM touched ORDER BY content").compactMap { $0.str("content") }
    #expect(updated == ["반복"])
    let items = try snap.loadItems(projectId: id).values
    #expect(items.count == 3)
    let shared = try #require(items.first { $0.content == "반복" })
    #expect(Set(shared.sources).count == 2)
    #expect(shared.firstTs == Date(timeIntervalSince1970: 102))
    #expect(shared.lastTs == Date(timeIntervalSince1970: 103))
    #expect(items.first { $0.content == "그대로" }?.sources.count == 1)
    #expect(items.first { $0.content == "신규" }?.sources.count == 1)
}
