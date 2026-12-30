// 4개 공급자, 100개 세션으로 나눈 합성 부하. scripts/check-history-scale.sh에서만 실행.
import Foundation
import InfinityCore
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
guard root.lastPathComponent.hasPrefix("scale-"), root.deletingLastPathComponent().lastPathComponent == "build" else {exit(64)}
let paths = RuntimePaths()
guard paths.brain.resolvingSymlinksInPath().path == root.appendingPathComponent("Brain").path,
      paths.support.resolvingSymlinksInPath().path == root.appendingPathComponent("Support").path,
      !FileManager.default.fileExists(atPath: paths.brain.appendingPathComponent("memory.db").path) else { exit(64) }
let store = try Store(path: paths.brain.appendingPathComponent("memory.db").path)
let coordinator = SnapCoordinator(store: store, brain: paths.brain)
let scope = Policy.Project(root: root.path)
let id = ProjectIdentity.projectId(root: scope.root)
func add(_ i: Int) throws {
    let body = i % 10 == 0 ? "[할일 key-\(i)] 검증 대상 \(i)" : "개발용 예시 \(i)"
    let agents: [AgentType] = [.codex, .claude, .antigravity, .hermes]
    let event = CommonEvent(agentType: agents[i%4], sessionId: "MOCK-\(i%100)", projectId: id, projectRoot: root.path,
                            eventType: .promptSubmitted, timestamp: Date(timeIntervalSince1970: Double(i+100)),
                            origin: .devMock, sourceName: "MOCK", providerKeys: ["prompt_id": String(i)],
                            payload: ["text": body], verification: .userStated)
    guard try store.insert(event) else { exit(1) }
}
func measure(_ name: String, _ work: () throws -> Void) rethrows {
    let t = ProcessInfo.processInfo.systemUptime
    try work()
    print(name, (ProcessInfo.processInfo.systemUptime - t) * 1000)
}
try measure("insert_ms") {for i in 1...20000 {try add(i)}}
var timings: [(String, TimeInterval)] = []
coordinator.hooks.stageTiming = { timings.append(($0, $1)) }
func reportStages(_ label: String) {
    for (name, seconds) in timings { print(label + "_" + name + "_ms", seconds * 1000) }
    timings.removeAll(keepingCapacity: true)
}
try measure("batch_ms") {guard try coordinator.snap(projectId: id, publicationPolicy: Policy(projects: [scope])).status == .verified else {exit(1)}}
reportStages("batch")
try add(20001)
try measure("single_ms") {guard try coordinator.snap(projectId: id, publicationPolicy: Policy(projects: [scope])).status == .verified else {exit(1)}}
reportStages("single")
for _ in 0..<5 {
    try measure("sessions_ms") {guard try store.sessions().count == 100 else {exit(1)}}
    try measure("search_ms") {
        let page = try coordinator.context(project: scope, policy: Policy(projects:[scope]), query: "검증 대상 20000")
        guard page.entries.count == 1, page.entries[0].citations.count == 1 else {exit(1)}
    }
}
