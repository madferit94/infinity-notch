import Foundation
import Testing
@testable import InfinityCore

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
